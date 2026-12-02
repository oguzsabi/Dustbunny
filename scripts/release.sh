#!/bin/bash
# Makes a notarized DMG ready to attach to a GitHub release: build/Dustbunny-<version>.dmg
#
# One-time setup:
#   1. A "Developer ID Application" certificate in your keychain
#      (Xcode → Settings → Accounts → Manage Certificates → + → Developer ID Application).
#   2. Notarization credentials saved in the keychain under the name "notary":
#        xcrun notarytool store-credentials notary --apple-id <your Apple ID> --team-id <your team ID>
#      (it asks for an app-specific password from appleid.apple.com)
#
# Then:  scripts/release.sh
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${NOTARY_PROFILE:-notary}"
VERSION="$(cat VERSION)"

IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
  | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
if [[ -z "$IDENTITY" ]]; then
  echo "No 'Developer ID Application' certificate found. See the setup notes at the top of this script." >&2
  exit 1
fi
if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
  echo "No notarization credentials named '$PROFILE'. See the setup notes at the top of this script." >&2
  exit 1
fi

UNIVERSAL=1 SIGN_IDENTITY="$IDENTITY" scripts/build-app.sh

# Disk image with a shortcut to Applications, so people can drag the app over
DMG="build/Dustbunny-${VERSION}.dmg"
STAGE="build/dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R build/Dustbunny.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Dustbunny" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

echo "Sending to Apple for notarization (usually a few minutes)…"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature -v "$DMG"

shasum -a 256 "$DMG"
echo
echo "Ready: $PWD/$DMG"
echo "To publish:  gh release create v${VERSION} \"$DMG\" --title \"Dustbunny ${VERSION}\" --notes \"…\""
