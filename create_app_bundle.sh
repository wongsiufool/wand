#!/bin/bash

# Assembles Wand.app from scratch and signs it with hardened runtime + Wand.entitlements.
# The bundle is always built in a fresh directory and then moved into place, so nothing
# from an earlier Wand.app (deleted resources, old binary) can leak into it (NEW-18).
#
# Standalone: ./create_app_bundle.sh  → ./Wand.app from ./Wand, ad-hoc signed.
# create_dmg.sh drives it through the environment:
#   BINARY=<file>          universal binary to bundle (default ./Wand)
#   HELPER_BINARY=<file>   universal login-item helper (default ./WandLoginHelper), bundled at
#                          Contents/Library/LoginItems/WandLoginHelper.app and signed on its own
#   OUTPUT_DIR=<dir>       where Wand.app is created (default .)
#   SIGN_IDENTITY=<id>     codesign identity (default "-", ad-hoc)
#   SIGN_TIMESTAMP=none    real identity without a secure timestamp (devtest builds: not
#                          notarized, so no timestamp needed and no network round trip)
# Version comes from the VERSION file only (REL-02); CFBundleVersion is the commit count.

set -euo pipefail

APP_NAME="Wand"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"
source scripts/version.sh

BINARY="${BINARY:-$APP_NAME}"
HELPER_BINARY="${HELPER_BINARY:-WandLoginHelper}"
HELPER_NAME="WandLoginHelper"
HELPER_ID="com.wand.app.LoginHelper"
OUTPUT_DIR="${OUTPUT_DIR:-.}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
SIGN_TIMESTAMP="${SIGN_TIMESTAMP:-}"
APP_BUNDLE="${OUTPUT_DIR}/${APP_NAME}.app"

if [ ! -f "$BINARY" ]; then
    echo "Error: $BINARY executable not found."
    echo "Please build first with: ./build.sh"
    exit 1
fi
if [ ! -f "$HELPER_BINARY" ]; then
    echo "Error: $HELPER_BINARY (login-item helper) not found."
    echo "Please build first with: ./build.sh"
    exit 1
fi
if [ ! -f "${APP_NAME}.entitlements" ]; then
    # Signing is not optional — without the bluetooth entitlement, IOHIDManager won't
    # deliver the Siri Remote on macOS 14+. Fail loudly instead of shipping a broken app.
    echo "ERROR: ${APP_NAME}.entitlements not found — cannot sign. Aborting." >&2
    exit 1
fi
if [ ! -d "${APP_NAME}.iconset" ]; then
    echo "ERROR: ${APP_NAME}.iconset not found. Aborting." >&2
    exit 1
fi

VERSION="$(wand_read_version "$SCRIPT_DIR")"
BUILD_NUMBER="$(wand_build_number "$SCRIPT_DIR")"
SOURCE_COMMIT="$(wand_source_commit "$SCRIPT_DIR")"

echo "Creating app bundle: $APP_BUNDLE ($VERSION build $BUILD_NUMBER, $SOURCE_COMMIT)"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/wand-bundle.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
STAGED_APP="$STAGE/${APP_NAME}.app"

mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"
cp "$BINARY" "$STAGED_APP/Contents/MacOS/$APP_NAME"
chmod +x "$STAGED_APP/Contents/MacOS/$APP_NAME"

# Icon is generated straight into the bundle, never copied from a leftover .icns.
iconutil -c icns "${APP_NAME}.iconset" -o "$STAGED_APP/Contents/Resources/${APP_NAME}.icns"

# Copy localized strings into the app bundle.
for LPROJ in en.lproj zh-Hans.lproj; do
    cp -R "$LPROJ" "$STAGED_APP/Contents/Resources/"
done

cat > "$STAGED_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>$APP_NAME</string>
	<key>CFBundleIdentifier</key>
	<string>com.wand.app</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$APP_NAME</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleVersion</key>
	<string>$BUILD_NUMBER</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION</string>
	<key>WandSourceCommit</key>
	<string>$SOURCE_COMMIT</string>
	<key>CFBundleIconFile</key>
	<string>Wand</string>
	<key>NSHumanReadableCopyright</key>
	<string>Copyright © 2026 Wand Contributors</string>
	<key>LSMinimumSystemVersion</key>
	<string>11.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
	<key>NSBluetoothAlwaysUsageDescription</key>
	<string>Wand needs Bluetooth access to connect to your Siri Remote trackpad.</string>
	<key>NSBluetoothPeripheralUsageDescription</key>
	<string>Wand needs Bluetooth access to connect to your Siri Remote trackpad.</string>
</dict>
</plist>
EOF
plutil -lint "$STAGED_APP/Contents/Info.plist" >/dev/null

# FEAT-03: the macOS 11–12 login item. A background-only app that just launches Wand.
HELPER_APP="$STAGED_APP/Contents/Library/LoginItems/${HELPER_NAME}.app"
mkdir -p "$HELPER_APP/Contents/MacOS"
cp "$HELPER_BINARY" "$HELPER_APP/Contents/MacOS/$HELPER_NAME"
chmod +x "$HELPER_APP/Contents/MacOS/$HELPER_NAME"
cat > "$HELPER_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>$HELPER_NAME</string>
	<key>CFBundleIdentifier</key>
	<string>$HELPER_ID</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$HELPER_NAME</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleVersion</key>
	<string>$BUILD_NUMBER</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION</string>
	<key>LSMinimumSystemVersion</key>
	<string>11.0</string>
	<key>LSBackgroundOnly</key>
	<true/>
</dict>
</plist>
EOF
plutil -lint "$HELPER_APP/Contents/Info.plist" >/dev/null

# Sign with hardened runtime + entitlements. Required on modern macOS (14+) for
# IOHIDManager to deliver Bluetooth HID devices like the Siri Remote to the app.
# A real identity also gets a secure timestamp (required for notarization).
echo "Signing with hardened runtime + entitlements (identity: $SIGN_IDENTITY)..."
if [ "$SIGN_IDENTITY" = "-" ]; then
    SIGN_FLAGS=(--sign -)
else
    if [ "$SIGN_TIMESTAMP" = "none" ]; then TIMESTAMP_FLAG="--timestamp=none"; else TIMESTAMP_FLAG="--timestamp"; fi
    SIGN_FLAGS=("$TIMESTAMP_FLAG" --sign "$SIGN_IDENTITY")
fi
# The helper first (inside out), with the same identity and hardened runtime; it needs no
# entitlements. Then the app, whose signature seals the signed helper.
codesign --force --options=runtime "${SIGN_FLAGS[@]}" "$HELPER_APP"
codesign --verify --strict "$HELPER_APP"
codesign --force --options=runtime --entitlements "${APP_NAME}.entitlements" "${SIGN_FLAGS[@]}" "$STAGED_APP"
codesign --verify --strict --deep "$STAGED_APP"

mkdir -p "$OUTPUT_DIR"
rm -rf "$APP_BUNDLE"
mv "$STAGED_APP" "$APP_BUNDLE"

echo ""
echo "✓ App bundle created: $APP_BUNDLE"
codesign -dvv "$APP_BUNDLE" 2>&1 | grep -E "(flags|Identifier)" || true
[ "$OUTPUT_DIR" = "." ] || exit 0
echo ""
echo "You can now:"
echo "  1. Double-click $APP_BUNDLE to run it"
echo "  2. Or run: open $APP_BUNDLE"
echo ""
echo "Note: You'll need to grant Accessibility permissions in:"
echo "  System Settings → Privacy & Security → Accessibility"
