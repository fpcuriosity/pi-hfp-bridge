#!/usr/bin/env bash
# Build mac-hfp as a proper .app bundle (Dock icon, stable identity for the mic
# permission). Output: mac-hfp.app next to this script. Launch with: open mac-hfp.app
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="mac-hfp.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/mac-hfp "$APP/Contents/MacOS/mac-hfp"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>              <string>mac-hfp</string>
  <key>CFBundleDisplayName</key>       <string>mac-hfp</string>
  <key>CFBundleIdentifier</key>        <string>com.machfp.app</string>
  <key>CFBundleExecutable</key>        <string>mac-hfp</string>
  <key>CFBundlePackageType</key>       <string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key>           <string>1</string>
  <key>LSMinimumSystemVersion</key>    <string>13.0</string>
  <key>NSHighResolutionCapable</key>   <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>mac-hfp streams your microphone to the phone during calls.</string>
</dict>
</plist>
PLIST

# Ad-hoc sign so the bundle has a stable identity for TCC (mic) permission.
codesign --force --deep --sign - "$APP" 2>/dev/null || true

echo "built $APP  —  launch with: open $APP"
