#!/bin/bash

# Build script for Wand — a thin wrapper around SwiftPM (Package.swift is the only source list).
# Produces a universal (arm64 + x86_64) release binary at ./Wand, which create_app_bundle.sh
# picks up. create_dmg.sh calls it with a fresh scratch path so releases never reuse objects:
#   WAND_SCRATCH_PATH=<dir>   SwiftPM build directory (default .build, incremental)
#   WAND_OUTPUT=<file>        where the universal binary is copied (default ./Wand)
# Make sure Xcode Command Line Tools are installed: xcode-select --install

set -euo pipefail

cd "$(dirname "$0")"

REQUIRED_ARCHS=(arm64 x86_64)
OUTPUT="${WAND_OUTPUT:-Wand}"
SWIFT_FLAGS=(-c release)
if [ -n "${WAND_SCRATCH_PATH:-}" ]; then
    SWIFT_FLAGS+=(--scratch-path "$WAND_SCRATCH_PATH")
fi
for arch in "${REQUIRED_ARCHS[@]}"; do
    SWIFT_FLAGS+=(--arch "$arch")
done

if ! xcrun --show-sdk-path --sdk macosx >/dev/null 2>&1; then
    echo "Error: macOS SDK not found. Please install Xcode Command Line Tools:"
    echo "  xcode-select --install"
    exit 1
fi

echo "Building Wand (release, ${REQUIRED_ARCHS[*]})..."
swift build "${SWIFT_FLAGS[@]}"

BIN_DIR=$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)
PRODUCT="$BIN_DIR/Wand"
if [ ! -f "$PRODUCT" ]; then
    echo "✗ Build failed: $PRODUCT not found"
    exit 1
fi

rm -f "$OUTPUT"
cp "$PRODUCT" "$OUTPUT"

# Verify the binary is really universal — a silently thin binary would break Intel users.
ARCHS=$(lipo -archs "$OUTPUT")
for arch in "${REQUIRED_ARCHS[@]}"; do
    if [[ " $ARCHS " != *" $arch "* ]]; then
        echo "✗ Build failed: $OUTPUT is missing the $arch slice (has: $ARCHS)"
        exit 1
    fi
done

echo ""
echo "✓ Build successful! $OUTPUT ($ARCHS)"
[ -z "${WAND_OUTPUT:-}" ] || exit 0
echo ""
echo "To create a proper macOS app bundle, run:"
echo "  ./create_app_bundle.sh"
echo ""
echo "Or run directly with:"
echo "  ./Wand"
