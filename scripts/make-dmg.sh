#!/bin/sh
# Makes build/OpenBanter.dmg, the file people download.
#
# For other people's Macs to open it without a warning it must be signed with a
# "Developer ID Application" certificate and checked by Apple (notarized):
#
#   OPENBANTER_DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
#   OPENBANTER_NOTARY_PROFILE="a profile saved with: xcrun notarytool store-credentials" \
#   ./scripts/make-dmg.sh
#
# Without those two it still makes a disk image, for your own testing only.
set -e
cd "$(dirname "$0")/.."
OPENBANTER_SIGN_IDENTITY="${OPENBANTER_DEVELOPER_ID:--}" ./scripts/build-app.sh
APP="${OPENBANTER_APP:-build/OpenBanter.app}"
DMG="build/OpenBanter.dmg"

if [ -n "$OPENBANTER_DEVELOPER_ID" ]; then
  # Apple requires the hardened runtime and a timestamp on everything inside.
  codesign --force --options runtime --timestamp --sign "$OPENBANTER_DEVELOPER_ID" "$APP/Contents/Helpers/whisper-cli"
  codesign --force --options runtime --timestamp --entitlements scripts/OpenBanter.entitlements \
    --sign "$OPENBANTER_DEVELOPER_ID" "$APP"
  codesign --verify --strict --deep "$APP"
fi

STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "OpenBanter" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
rm -rf "$STAGE"

if [ -n "$OPENBANTER_DEVELOPER_ID" ] && [ -n "$OPENBANTER_NOTARY_PROFILE" ]; then
  codesign --force --timestamp --sign "$OPENBANTER_DEVELOPER_ID" "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$OPENBANTER_NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  echo "Made $DMG, signed and checked by Apple. Ready to hand out."
else
  echo "Made $DMG for local testing. It is NOT signed for other people's Macs:"
  echo "set OPENBANTER_DEVELOPER_ID and OPENBANTER_NOTARY_PROFILE (see the top of this script)."
fi
