#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "Building Drawl (release)..."
nice -n 15 swift build -c release -j 4

BIN_PATH=".build/release/Drawl"

APP_DIR="$ROOT_DIR/build/Drawl.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"

cp "$BIN_PATH" "$MACOS_DIR/Drawl"
chmod +x "$MACOS_DIR/Drawl"

cat > "$CONTENTS_DIR/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Drawl</string>
    <key>CFBundleExecutable</key>
    <string>Drawl</string>
    <key>CFBundleIdentifier</key>
    <string>com.kadirbalalan.drawl</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Drawl</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Drawl asks Music which song is playing and how far into it you are.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "Ad-hoc signing build/Drawl.app with stable designated requirement..."
codesign --force -s - -r='designated => identifier "com.kadirbalalan.drawl"' "$APP_DIR"

echo "Built and signed: $APP_DIR"
codesign -dvv "$APP_DIR" 2>&1 | grep -E "Identifier|Signature|Designated" || true
