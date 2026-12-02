#!/bin/bash
# Packs build/Dustbunny.app into build/Dustbunny-<version>.dmg: a window with the app,
# an arrow and an Applications shortcut, so people drag the app over to install it.
#
#   scripts/build-app.sh && scripts/make-dmg.sh
#   SIGN_IDENTITY="Developer ID Application: …" scripts/make-dmg.sh   # also signs the image
#   DMG_LAYOUT=0 scripts/make-dmg.sh   # skip the Finder window styling (no Finder automation)
#
# The styling step asks Finder to arrange the window, so the first run may ask you to allow
# Terminal to control Finder.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(cat VERSION)"
APP="build/Dustbunny.app"
[[ -d "$APP" ]] || { echo "Build the app first: scripts/build-app.sh" >&2; exit 1; }

DMG="build/Dustbunny-${VERSION}.dmg"
RW="build/Dustbunny-rw.dmg"
STAGE="build/dmg"
VOLNAME="Dustbunny ${VERSION}"
rm -rf "$STAGE" "$DMG" "$RW"
mkdir -p "$STAGE/.background"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

# Background at 1x and 2x, merged so Retina screens get the sharp one (the app only writes new files)
rm -f build/dmg-bg.png build/dmg-bg@2x.png
"$APP/Contents/MacOS/Dustbunny" --render-dmg-background build/dmg-bg.png 1
"$APP/Contents/MacOS/Dustbunny" --render-dmg-background build/dmg-bg@2x.png 2
tiffutil -cathidpicheck build/dmg-bg.png build/dmg-bg@2x.png -out "$STAGE/.background/background.tiff" 2>/dev/null
rm -f build/dmg-bg.png build/dmg-bg@2x.png

hdiutil create -volname "$VOLNAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$RW" >/dev/null

if [[ "${DMG_LAYOUT:-1}" == "1" ]]; then
  DEVICE="$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | awk '/Apple_HFS/ {print $1}')"
  if ! osascript <<APPLESCRIPT
tell application "Finder"
  tell disk "$VOLNAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 860, 520}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "Dustbunny.app" of container window to {170, 200}
    set position of item "Applications" of container window to {490, 200}
    close
    open
    update without registering applications
    delay 1
    close
  end tell
end tell
APPLESCRIPT
  then
    echo "Finder styling skipped (Finder automation not allowed?). The image still works." >&2
  fi
  sync
  hdiutil detach "$DEVICE" -quiet || hdiutil detach "$DEVICE" -force -quiet
fi

hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
rm -f "$RW"
rm -rf "$STAGE"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
  echo "Built $PWD/$DMG"
else
  echo "Built $PWD/$DMG (unsigned and not notarized: for testing only; scripts/release.sh makes the one to share)"
fi
