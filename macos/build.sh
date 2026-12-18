#!/usr/bin/env bash
# Builds build/LocalShot.app (universal: Apple Silicon + Intel) and build/LocalShot.dmg.
# Run on macOS 14+ with Xcode or the Command Line Tools installed.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${VERSION:-1.0.0}"
BUILD="${BUILD_NUMBER:-1}"
APP="build/LocalShot.app"

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
  echo "==> Compiling for $arch"
  swiftc -O -swift-version 5 -parse-as-library \
    -target "$arch-apple-macos14.0" \
    Sources/*.swift -o "build/LocalShot-$arch"
done
lipo -create -output "$APP/Contents/MacOS/LocalShot" build/LocalShot-arm64 build/LocalShot-x86_64

sed -e "s/VERSION/$VERSION/" -e "s/BUILD/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"

echo "==> Building icon"
ICONSET="build/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Sign with a stable certificate when one exists, so macOS keeps the Screen
# Recording permission across rebuilds. Ad-hoc signatures change every build.
# `find-identity -v` still lists revoked/expired certificates, marked with a
# trailing "(CSSMERR_...)", so drop those. Sign by SHA-1 hash, because a valid
# and a revoked certificate can share the same name.
IDENTITY="${SIGN_IDENTITY:-}"
IDENTITY_NAME="$IDENTITY"
if [[ -z "$IDENTITY" ]]; then
  LINE=$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -E '"(Apple Development|Developer ID Application|LocalShot Signing)' \
    | grep -v 'CSSMERR_' | head -1 || true)
  if [[ -n "$LINE" ]]; then
    IDENTITY=$(awk '{print $2}' <<<"$LINE")
    IDENTITY_NAME=$(sed -E 's/^[^"]*"([^"]*)".*/\1/' <<<"$LINE")
  fi
fi
if [[ -n "$IDENTITY" ]]; then
  echo "==> Signing with: $IDENTITY_NAME"
  codesign --force --deep --options runtime --entitlements Resources/LocalShot.entitlements --sign "$IDENTITY" "$APP"
else
  echo "==> Signing (ad-hoc) - Screen Recording must be re-allowed after each rebuild"
  codesign --force --deep --entitlements Resources/LocalShot.entitlements --sign - "$APP"
fi
codesign --verify --verbose "$APP"

echo "==> Creating DMG"
STAGE="build/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "LocalShot" -srcfolder "$STAGE" -ov -format UDZO "build/LocalShot.dmg"
rm -rf "$STAGE" build/LocalShot-arm64 build/LocalShot-x86_64 "$ICONSET"

echo "==> Done: build/LocalShot.dmg"
