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

# Optional, git-ignored: scripts/release.local with TEAM_ID=XXXXXXXXXX
[[ -f scripts/release.local ]] && source scripts/release.local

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
  echo "  xcrun notarytool store-credentials $PROFILE --apple-id <your Apple ID> --team-id ${TEAM_ID:-<your team ID>}" >&2
  exit 1
fi

# Nothing ships unless the tests pass (PrivacyTests among them).
swift test

UNIVERSAL=1 SIGN_IDENTITY="$IDENTITY" scripts/build-app.sh

# Notarize the app on its own and staple its ticket before it goes into the disk image, so the
# copy people drag to Applications carries its own ticket and Gatekeeper can check it offline.
APPZIP="build/Dustbunny-${VERSION}-app.zip"
ditto -c -k --keepParent build/Dustbunny.app "$APPZIP"
echo "Sending the app to Apple for notarization (usually a few minutes)…"
xcrun notarytool submit "$APPZIP" --keychain-profile "$PROFILE" --wait
xcrun stapler staple build/Dustbunny.app
rm -f "$APPZIP"

# Disk image with the drag-to-Applications window
DMG="build/Dustbunny-${VERSION}.dmg"
SIGN_IDENTITY="$IDENTITY" scripts/make-dmg.sh

echo "Sending the disk image to Apple for notarization (usually a few minutes)…"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature -v "$DMG"

SHA256=$(shasum -a 256 "$DMG" | cut -d ' ' -f 1)
echo "sha256: $SHA256"
echo
echo "Ready: $PWD/$DMG"
echo "To publish:  gh release create v${VERSION} \"$DMG\" --title \"Dustbunny ${VERSION}\" --notes \"…\""
echo "Then Homebrew: in oguzsabi/homebrew-tap, set Casks/dustbunny.rb to version \"${VERSION}\" and sha256 \"${SHA256}\"."
