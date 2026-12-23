#!/bin/sh
# Builds the app and wraps it in a double-clickable bundle at build/OpenBanter.app
set -e
cd "$(dirname "$0")/.."
swift build -c release
APP="${OPENBANTER_APP:-build/OpenBanter.app}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
# The speech-to-text program travels inside the app, so nobody has to install it.
if ./scripts/build-whisper.sh; then
  cp build/whisper/whisper-cli "$APP/Contents/Helpers/whisper-cli"
  cp build/whisper/LICENSE-whisper.cpp "$APP/Contents/Resources/LICENSE-whisper.cpp"
else
  rmdir "$APP/Contents/Helpers"
  echo "Building without the speech program; the app will look for whisper-cli on this Mac instead."
fi
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp .build/release/OpenBanter "$APP/Contents/MacOS/OpenBanter"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>OpenBanter</string>
  <key>CFBundleDisplayName</key><string>OpenBanter</string>
  <key>CFBundleIdentifier</key><string>local.openbanter</string>
  <key>CFBundleExecutable</key><string>OpenBanter</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.5.4</string>
  <key>CFBundleVersion</key><string>13</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>OpenBanter listens to your voice so you can talk with your coding assistant hands-free. Audio stays on this Mac.</string>
  <key>NSDesktopFolderUsageDescription</key><string>An assistant running in OpenBanter is reading files in the folder you chose for a conversation, and that folder includes this one. Choose Don't Allow if it has no business here; nothing else stops working.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>An assistant running in OpenBanter is reading files in the folder you chose for a conversation, and that folder includes this one. Choose Don't Allow if it has no business here; nothing else stops working.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>An assistant running in OpenBanter is reading files in the folder you chose for a conversation, and that folder includes this one. Choose Don't Allow if it has no business here; nothing else stops working.</string>
  <key>NSAppleMusicUsageDescription</key><string>An assistant running in OpenBanter is reading files in the folder you chose for a conversation, and that folder includes this one. Choose Don't Allow if it has no business here; nothing else stops working.</string>
  <key>NSPhotoLibraryUsageDescription</key><string>An assistant running in OpenBanter is reading files in the folder you chose for a conversation, and that folder includes this one. Choose Don't Allow if it has no business here; nothing else stops working.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>An assistant running in OpenBanter is reading files in the folder you chose for a conversation, and that folder includes this one. Choose Don't Allow if it has no business here; nothing else stops working.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>An assistant running in OpenBanter is reading files in the folder you chose for a conversation, and that folder includes this one. Choose Don't Allow if it has no business here; nothing else stops working.</string>
  <key>NSFileProviderDomainUsageDescription</key><string>An assistant running in OpenBanter is reading files in the folder you chose for a conversation, and that folder includes this one. Choose Don't Allow if it has no business here; nothing else stops working.</string>
</dict>
</plist>
PLIST
# Sign with a real certificate when one exists, so macOS keeps the microphone
# permission between rebuilds. Falls back to an unsigned-style local signature.
# For a copy to hand to other people, use scripts/make-dmg.sh instead.
IDENTITY="${OPENBANTER_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print $2; exit}')}"
sign() {
  for item in "$APP/Contents/Helpers/whisper-cli" "$APP"; do
    [ -e "$item" ] || continue
    codesign --force --sign "$1" "$item" >/dev/null 2>&1 || return 1
  done
}
if [ -n "$IDENTITY" ] && sign "$IDENTITY"; then
  echo "Signed with certificate $IDENTITY"
else
  sign -
  echo "Signed locally (microphone permission may be asked again after each rebuild)"
fi
echo "Built $APP"
