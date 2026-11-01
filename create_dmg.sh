#!/bin/bash

# Builds, signs, notarizes and packages Wand into a drag-to-install DMG.
# Uses only tools shipped with macOS / Xcode (swift, iconutil, codesign, hdiutil, notarytool).
#
# Usage:
#   NOTARY_PROFILE=wand-notary ./create_dmg.sh   # release: Developer ID + notarize + staple
#   DEVID_TEST=1 ./create_dmg.sh                 # test build: Developer ID signed, not notarized
#   ALLOW_ADHOC=1 ./create_dmg.sh                # local development build, ad-hoc signed
#   SIGN_IDENTITY="Developer ID Application: ..." NOTARY_PROFILE=... ./create_dmg.sh
#
# Release gates (REL-01 / REL-02 / NEW-17 / NEW-18) — any failure exits non-zero, no DMG:
#   - The version comes only from the VERSION file and must be MAJOR.MINOR.PATCH; a version
#     tag on HEAD must match it.
#   - Release only: the build number (commit count) must not be lower than any earlier release
#     in dist/ or any version tag, nor reuse one for another commit; shallow clones fail.
#   - A release needs a clean working tree, a Developer ID Application identity in the
#     keychain and NOTARY_PROFILE. It never falls back to ad-hoc signing.
#   - ALLOW_ADHOC=1 is the only way to get an ad-hoc build. It may come from a dirty tree, is
#     not notarized, and is named Wand-<version>-adhoc.dmg. It only runs on this Mac.
#   - DEVID_TEST=1 is a test build signed with the keychain's Developer ID Application identity
#     (hardened runtime, the exact entitlements, signed DMG). Its designated requirement is the
#     bundle id + team, so Accessibility / Input Monitoring grants survive installing the next
#     test build (an ad-hoc build's cdhash changes every time). Not notarized: no NOTARY_PROFILE,
#     may come from a dirty tree, no build-number gate, no Gatekeeper check. Named
#     Wand-<version>-devtest.dmg. ALLOW_ADHOC=1 and DEVID_TEST=1 together is an error.
#   - Every run compiles from scratch (fresh SwiftPM scratch path) and assembles the app in a
#     fresh temporary directory; nothing from ./Wand, ./Wand.app or .build is reused.
#   - The final DMG is mounted and the app inside it is checked: universal binary, strict
#     signature, hardened runtime, exact entitlements, version / build / commit in Info.plist,
#     the login-item helper (universal, its own signature with the same identity and team,
#     hardened runtime, identifier, build), and (release) Gatekeeper acceptance.
#
# Output in dist/ (DIST_DIR overrides): the DMG, <dmg>.sha256 and <name>.build-info.txt with
# the source commit, versions, signing, and SHA-256 of the DMG and of the app binary.
#
# NOTARY_PROFILE is a notarytool keychain profile, created once via:
#   xcrun notarytool store-credentials <name> --apple-id <id> --team-id <team>

set -euo pipefail

APP_NAME="Wand"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"
source scripts/version.sh

fail() {
    echo "✗ $*" >&2
    exit 1
}

# 0. Preflight — everything that can be decided before compiling.
FILE_VERSION="$(wand_read_version "$SCRIPT_DIR")"
if [ -n "${VERSION:-}" ] && [ "$VERSION" != "$FILE_VERSION" ]; then
    fail "VERSION=$VERSION in the environment disagrees with the VERSION file ($FILE_VERSION). Edit the VERSION file instead."
fi
VERSION="$FILE_VERSION"
wand_check_tag "$SCRIPT_DIR" "$VERSION"

# The keychain's Developer ID Application identity (SIGN_IDENTITY, if set, must be one).
find_developer_id() {
    local ids
    ids="$(security find-identity -v -p codesigning 2>/dev/null | grep '"Developer ID Application: ' || true)"
    if [ -z "${SIGN_IDENTITY:-}" ]; then
        SIGN_IDENTITY="$(head -1 <<<"$ids" | grep -o '"[^"]*"' | tr -d '"' || true)"
        if [ -z "$SIGN_IDENTITY" ]; then
            fail "No Developer ID Application certificate in the keychain. Releases and devtest builds are never ad-hoc signed; set ALLOW_ADHOC=1 for a local build."
        fi
    elif ! grep -Fq -- "\"$SIGN_IDENTITY\"" <<<"$ids" && ! grep -Fq -- " $SIGN_IDENTITY " <<<"$ids"; then
        fail "SIGN_IDENTITY '$SIGN_IDENTITY' is not a valid Developer ID Application identity in the keychain."
    fi
}

if [ "${ALLOW_ADHOC:-}" = "1" ] && [ "${DEVID_TEST:-}" = "1" ]; then
    fail "ALLOW_ADHOC=1 and DEVID_TEST=1 are mutually exclusive: pick an ad-hoc build or a Developer ID test build."
fi

if [ "${DEVID_TEST:-}" = "1" ]; then
    MODE="devtest"
    find_developer_id
    ARTIFACT_BASE="${APP_NAME}-${VERSION}-devtest"
    echo "⚠️  DEVID_TEST=1: Developer ID signed test build — not notarized."
    echo "Signing identity: $SIGN_IDENTITY"
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        echo "    (NOTARY_PROFILE is ignored for devtest builds)"
    fi
elif [ "${ALLOW_ADHOC:-}" = "1" ]; then
    MODE="adhoc"
    SIGN_IDENTITY="-"
    ARTIFACT_BASE="${APP_NAME}-${VERSION}-adhoc"
    echo "⚠️  ALLOW_ADHOC=1: ad-hoc signed development build — not notarized, runs only on this Mac."
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        echo "    (NOTARY_PROFILE is ignored for ad-hoc builds)"
    fi
else
    MODE="release"
    if [ -n "$(git status --porcelain)" ]; then
        git status --short >&2
        fail "Working tree has uncommitted changes. Commit them for a release, or set ALLOW_ADHOC=1 for a local development build."
    fi
    find_developer_id
    if [ -z "${NOTARY_PROFILE:-}" ]; then
        fail "NOTARY_PROFILE is not set. A release must be notarized (see the header for creating a profile), or set ALLOW_ADHOC=1 for a local build."
    fi
    ARTIFACT_BASE="${APP_NAME}-${VERSION}"
    echo "Signing identity: $SIGN_IDENTITY"
    echo "Notary profile:   $NOTARY_PROFILE"
fi

DMG_NAME="${ARTIFACT_BASE}.dmg"
VOL_NAME="${APP_NAME} ${VERSION}"
DIST_DIR="${DIST_DIR:-$SCRIPT_DIR/dist}"
BUILD_NUMBER="$(wand_build_number "$SCRIPT_DIR")"
if [ "$MODE" = "release" ]; then
    wand_check_build_monotonic "$SCRIPT_DIR" "$BUILD_NUMBER" "$DIST_DIR"
fi

# Outputs of an earlier run with the same name are removed first, so a DMG in dist/ always
# comes from a run that passed every gate.
mkdir -p "$DIST_DIR"
rm -f "$DIST_DIR/$DMG_NAME" "$DIST_DIR/$DMG_NAME.sha256" "$DIST_DIR/${ARTIFACT_BASE}.build-info.txt"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/wand-release.XXXXXX")"
MOUNT_POINT=""
cleanup() {
    if [ -n "$MOUNT_POINT" ]; then
        hdiutil detach "$MOUNT_POINT" -quiet -force || true
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

# 1. Compile from scratch into the work directory.
echo "Building ${APP_NAME} ${VERSION} (build ${BUILD_NUMBER}) in $WORK..."
# SwiftPM leaves per-scratch-path lock files in TMPDIR; keep them inside the work directory.
mkdir -p "$WORK/tmp"
TMPDIR="$WORK/tmp" WAND_SCRATCH_PATH="$WORK/spm" WAND_OUTPUT="$WORK/$APP_NAME" \
    WAND_HELPER_OUTPUT="$WORK/WandLoginHelper" ./build.sh

# 2. Assemble + sign the app in a fresh directory.
SIGN_TIMESTAMP="$([ "$MODE" = devtest ] && echo none || true)" \
    BINARY="$WORK/$APP_NAME" HELPER_BINARY="$WORK/WandLoginHelper" OUTPUT_DIR="$WORK/app" \
    SIGN_IDENTITY="$SIGN_IDENTITY" ./create_app_bundle.sh
APP_BUNDLE="$WORK/app/${APP_NAME}.app"
SOURCE_COMMIT="$(plutil -extract WandSourceCommit raw -o - "$APP_BUNDLE/Contents/Info.plist")"

# 3. Stage the DMG contents (app + /Applications shortcut) and build a compressed DMG.
STAGING_DIR="$WORK/stage"
mkdir -p "$STAGING_DIR"
ditto "$APP_BUNDLE" "$STAGING_DIR/${APP_NAME}.app"
ln -s /Applications "$STAGING_DIR/Applications"

DMG="$WORK/$DMG_NAME"
echo "Building ${DMG_NAME}..."
hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGING_DIR" \
    -fs HFS+ \
    -format UDZO \
    "$DMG" >/dev/null

# 4. Devtest: sign the DMG. Release: sign it, notarize, staple, and require Gatekeeper to accept it.
if [ "$MODE" = "devtest" ]; then
    echo "Signing ${DMG_NAME}..."
    codesign --timestamp=none --identifier com.wand.app.dmg --sign "$SIGN_IDENTITY" "$DMG"
    codesign --verify --strict "$DMG" || fail "DMG signature does not verify"
fi
if [ "$MODE" = "release" ]; then
    echo "Signing ${DMG_NAME}..."
    codesign --timestamp --identifier com.wand.app.dmg --sign "$SIGN_IDENTITY" "$DMG"
    codesign --verify --strict "$DMG" || fail "DMG signature does not verify"

    echo "Submitting to Apple notary service (typically 1-5 minutes)..."
    if ! xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait \
        --output-format json > "$WORK/notary.json"; then
        cat "$WORK/notary.json" >&2 || true
        fail "notarytool submit failed"
    fi
    NOTARY_STATUS="$(plutil -extract status raw -o - "$WORK/notary.json" 2>/dev/null || echo unknown)"
    if [ "$NOTARY_STATUS" != "Accepted" ]; then
        cat "$WORK/notary.json" >&2
        fail "Notarization status is '$NOTARY_STATUS', not Accepted (details: xcrun notarytool log <id> --keychain-profile $NOTARY_PROFILE)"
    fi
    xcrun stapler staple "$DMG" || fail "stapler staple failed"
    xcrun stapler validate "$DMG" || fail "stapler validate failed"
    spctl -a -t open --context context:primary-signature -vv "$DMG" \
        || fail "Gatekeeper (spctl) rejects the DMG"
fi

# 5. Verify what users will actually get: mount the final DMG and check the app inside it.
echo "Verifying the app inside ${DMG_NAME}..."
hdiutil verify "$DMG" >/dev/null 2>&1 || fail "hdiutil verify failed"
MOUNT_POINT="$WORK/mnt"
mkdir -p "$MOUNT_POINT"
hdiutil attach "$DMG" -readonly -nobrowse -noautoopen -mountpoint "$MOUNT_POINT" >/dev/null
FINAL_APP="$MOUNT_POINT/${APP_NAME}.app"
FINAL_BIN="$FINAL_APP/Contents/MacOS/$APP_NAME"
FINAL_PLIST="$FINAL_APP/Contents/Info.plist"

MOUNTED_VOL="$(diskutil info "$MOUNT_POINT" | sed -n 's/^ *Volume Name: *//p')"
[ "$MOUNTED_VOL" = "$VOL_NAME" ] || fail "Volume name is '$MOUNTED_VOL', expected '$VOL_NAME'"

ARCHS="$(lipo -archs "$FINAL_BIN")"
for arch in x86_64 arm64; do
    [[ " $ARCHS " == *" $arch "* ]] || fail "App binary is missing the $arch slice (has: $ARCHS)"
done

codesign --verify --strict --deep "$FINAL_APP" || fail "App signature does not verify (codesign --verify --strict --deep)"
SIGN_INFO="$(codesign -dvv "$FINAL_APP" 2>&1)"
grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\([^)]*runtime' <<<"$SIGN_INFO" \
    || fail "App is not signed with the hardened runtime"
if [ "$MODE" = "release" ] || [ "$MODE" = "devtest" ]; then
    grep -Fq "Authority=$SIGN_IDENTITY" <<<"$SIGN_INFO" || grep -q '^Authority=Developer ID Application: ' <<<"$SIGN_INFO" \
        || fail "App is not signed with a Developer ID Application identity"
    # Not notarized, so Gatekeeper would reject a devtest app; that check is release-only.
    if [ "$MODE" = "release" ]; then
        spctl -a -t exec -vv "$FINAL_APP" || fail "Gatekeeper (spctl) rejects the app"
    fi
else
    grep -q '^Signature=adhoc' <<<"$SIGN_INFO" || fail "Expected an ad-hoc signature"
fi

codesign -d --entitlements - --xml "$FINAL_APP" 2>/dev/null > "$WORK/actual.entitlements"
plutil -convert xml1 -o "$WORK/actual.xml" "$WORK/actual.entitlements"
plutil -convert xml1 -o "$WORK/expected.xml" "${APP_NAME}.entitlements"
if ! diff -u "$WORK/expected.xml" "$WORK/actual.xml"; then
    fail "Signed entitlements differ from ${APP_NAME}.entitlements"
fi

# FEAT-03: the login-item helper, signed on its own with the same identity and team.
HELPER_APP="$FINAL_APP/Contents/Library/LoginItems/WandLoginHelper.app"
HELPER_BIN="$HELPER_APP/Contents/MacOS/WandLoginHelper"
[ -x "$HELPER_BIN" ] || fail "Login-item helper missing at Contents/Library/LoginItems/WandLoginHelper.app"
HELPER_ARCHS="$(lipo -archs "$HELPER_BIN")"
for arch in x86_64 arm64; do
    [[ " $HELPER_ARCHS " == *" $arch "* ]] || fail "Helper binary is missing the $arch slice (has: $HELPER_ARCHS)"
done
codesign --verify --strict "$HELPER_APP" || fail "Helper signature does not verify"
HELPER_INFO="$(codesign -dvv "$HELPER_APP" 2>&1)"
grep -q '^Identifier=com.wand.app.LoginHelper$' <<<"$HELPER_INFO" || fail "Helper identifier is not com.wand.app.LoginHelper"
grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\([^)]*runtime' <<<"$HELPER_INFO" || fail "Helper is not signed with the hardened runtime"
if [ "$MODE" = "release" ] || [ "$MODE" = "devtest" ]; then
    grep -q '^Authority=Developer ID Application: ' <<<"$HELPER_INFO" || fail "Helper is not signed with a Developer ID Application identity"
    APP_TEAM="$(sed -n 's/^TeamIdentifier=//p' <<<"$SIGN_INFO")"
    HELPER_TEAM="$(sed -n 's/^TeamIdentifier=//p' <<<"$HELPER_INFO")"
    [ -n "$APP_TEAM" ] && [ "$APP_TEAM" = "$HELPER_TEAM" ] || fail "Helper team ($HELPER_TEAM) differs from the app's ($APP_TEAM)"
else
    grep -q '^Signature=adhoc' <<<"$HELPER_INFO" || fail "Expected an ad-hoc signature on the helper"
fi
[ "$(plutil -extract CFBundleVersion raw -o - "$HELPER_APP/Contents/Info.plist")" = "$BUILD_NUMBER" ] \
    || fail "Helper CFBundleVersion is not $BUILD_NUMBER"

plist_value() { plutil -extract "$1" raw -o - "$FINAL_PLIST"; }
[ "$(plist_value CFBundleShortVersionString)" = "$VERSION" ] || fail "CFBundleShortVersionString is not $VERSION"
[ "$(plist_value CFBundleVersion)" = "$BUILD_NUMBER" ] || fail "CFBundleVersion is not $BUILD_NUMBER"
[ "$(plist_value WandSourceCommit)" = "$SOURCE_COMMIT" ] || fail "WandSourceCommit is not $SOURCE_COMMIT"

BINARY_SHA256="$(shasum -a 256 "$FINAL_BIN" | cut -d' ' -f1)"
hdiutil detach "$MOUNT_POINT" -quiet
MOUNT_POINT=""

# 6. Publish to dist/ with checksum and build record.
mv "$DMG" "$DIST_DIR/$DMG_NAME"
(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256")
DMG_SHA256="$(cut -d' ' -f1 < "$DIST_DIR/$DMG_NAME.sha256")"
cat > "$DIST_DIR/${ARTIFACT_BASE}.build-info.txt" <<EOF
name=$APP_NAME
version=$VERSION
build_number=$BUILD_NUMBER
source_commit=$SOURCE_COMMIT
mode=$MODE
signing_identity=$([ "$MODE" = adhoc ] && echo ad-hoc || echo "$SIGN_IDENTITY")
notarized=$([ "$MODE" = release ] && echo yes || echo no)
dmg=$DMG_NAME
dmg_sha256=$DMG_SHA256
app_binary_sha256=$BINARY_SHA256
app_archs=$ARCHS
built_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
macos=$(sw_vers -productVersion)
toolchain=$(swift --version 2>/dev/null | head -1)
EOF

echo ""
echo "✓ Created $DIST_DIR/$DMG_NAME ($(du -h "$DIST_DIR/$DMG_NAME" | cut -f1))"
echo "  version $VERSION (build $BUILD_NUMBER), source $SOURCE_COMMIT"
echo "  sha256 $DMG_SHA256"
if [ "$MODE" = "adhoc" ]; then
    echo "⚠️  Ad-hoc build: other Macs will refuse to open it. Not for distribution."
fi
if [ "$MODE" = "devtest" ]; then
    echo "⚠️  Devtest build: Developer ID signed but not notarized. Permission grants carry over"
    echo "    between devtest builds; Gatekeeper on other Macs will block it. Not for distribution."
fi
echo "To install: open the DMG and drag ${APP_NAME}.app onto the Applications folder."
