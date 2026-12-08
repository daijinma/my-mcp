#!/bin/zsh
# Build MyMCP.app (menu bar app + embedded `collab` CLI) into ./build.
#   scripts/bundle.sh                 release build, signed with the first "Apple Development" identity
#   SIGN_ID=- scripts/bundle.sh       ad-hoc signing
#   BUNDLE_ID=com.example.collab ...  override the bundle identifier
#   VERSION=1.2.0 scripts/bundle.sh   app version (default: latest git tag without the leading v)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
PKG=$ROOT/Packages/CollabKit
APP=$ROOT/build/MyMCP.app
# ponytail: bundle ID, data dir, keychain service and collabinbox:// stay from the old name so installs keep identity and friends.
BUNDLE_ID=${BUNDLE_ID:-dev.collabinbox.app}
TAG=$(git describe --tags --abbrev=0 2>/dev/null || true)
VERSION=${VERSION:-${TAG#v}}
VERSION=${VERSION:-0.0.0}
SIGN_ID=${SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development[^"]*\)".*/\1/p' | head -1)}
SIGN_ID=${SIGN_ID:--}

# ponytail: global git config sets safe.bareRepository=explicit, which breaks SwiftPM checkouts; scoped to this build only.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.bareRepository GIT_CONFIG_VALUE_0=all
# Universal (arm64 + x86_64) so one release zip runs on Apple Silicon and Intel Macs.
ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}" --package-path "$PKG" --product MyMCP
swift build -c release "${ARCHS[@]}" --package-path "$PKG" --product collab
BIN=$(swift build -c release "${ARCHS[@]}" --package-path "$PKG" --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MyMCP" "$APP/Contents/MacOS/MyMCP"
cp "$BIN/collab" "$APP/Contents/MacOS/collab"

# App icon: assets/AppIcon.png (512 px) → AppIcon.icns. ponytail: 1024 px slot is upscaled; drop in a 1024 px source when available.
ICONSET=$(mktemp -d)/AppIcon.iconset
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s assets/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) assets/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>MyMCP</string>
  <key>CFBundleDisplayName</key><string>MyMCP</string>
  <key>CFBundleExecutable</key><string>MyMCP</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSLocalNetworkUsageDescription</key><string>MyMCP 需要访问局域网，以便同事的 Mac 找到你并发送问题。</string>
  <key>NSBonjourServices</key><array><string>_collabinbox._tcp</string></array>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>$BUNDLE_ID.link</string>
    <key>CFBundleURLSchemes</key><array><string>collabinbox</string></array>
  </dict></array>
</dict></plist>
PLIST

codesign --force --options runtime --sign "$SIGN_ID" "$APP/Contents/MacOS/collab"
codesign --force --options runtime --sign "$SIGN_ID" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP (signed: $SIGN_ID)"
echo "CLI: ln -sf '$APP/Contents/MacOS/collab' ~/.local/bin/collab"
