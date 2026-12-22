#!/bin/sh
# Builds the app and wraps it in a double-clickable bundle at build/OpenCode Talk.app
set -e
cd "$(dirname "$0")/.."
swift build -c release
APP="build/OpenCode Talk.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/OpenCodeTalk "$APP/Contents/MacOS/OpenCodeTalk"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>OpenCode Talk</string>
  <key>CFBundleDisplayName</key><string>OpenCode Talk</string>
  <key>CFBundleIdentifier</key><string>local.opencode-talk</string>
  <key>CFBundleExecutable</key><string>OpenCodeTalk</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>OpenCode Talk listens to your voice so you can talk to OpenCode hands-free. Audio stays on this Mac.</string>
</dict>
</plist>
PLIST
# Sign with a real certificate when one exists, so macOS keeps the microphone
# permission between rebuilds. Falls back to an unsigned-style local signature.
IDENTITY="${OPENCODE_TALK_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print $2; exit}')}"
if [ -n "$IDENTITY" ] && codesign --force --sign "$IDENTITY" "$APP" >/dev/null 2>&1; then
  echo "Signed with certificate $IDENTITY"
else
  codesign --force --sign - "$APP" >/dev/null 2>&1
  echo "Signed locally (microphone permission may be asked again after each rebuild)"
fi
echo "Built $APP"
