#!/bin/bash
# Builds and signs build/Dustbunny.app.
#
#   scripts/build-app.sh                 # sign with the best certificate in your keychain
#   UNIVERSAL=1 scripts/build-app.sh     # Apple silicon + Intel in one app
#   SIGN_IDENTITY="Apple Development: …" scripts/build-app.sh   # pick a certificate
#   SIGN_IDENTITY=- scripts/build-app.sh # ad-hoc (no certificate)
#
# Certificate order: Developer ID Application (for sharing), then Apple Development (your own Macs), then ad-hoc.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(cat VERSION)"
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
BUNDLE_ID="com.oguzsabitay.dustbunny"

ARCH_ARGS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then ARCH_ARGS=(--arch arm64 --arch x86_64); fi

swift build -c release ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"}
BIN="$(swift build -c release ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} --show-bin-path)/Dustbunny"

APP="build/Dustbunny.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Dustbunny"

# App icon, drawn by the app itself
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET" build/icon-1024.png && mkdir -p "$ICONSET"
"$BIN" --render-icon build/icon-1024.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Dustbunny</string>
  <key>CFBundleDisplayName</key><string>Dustbunny</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleExecutable</key><string>Dustbunny</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© $(date +%Y) Oguz Sabitay. GPL-3.0 License.</string>
  <key>NSAppleEventsUsageDescription</key><string>Dustbunny asks Finder to empty the Trash, and to move items macOS protects to the Trash (Finder asks for your password), only when you tell it to.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Dustbunny looks for large files on your Desktop. It only looks; nothing moves until you say so.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Dustbunny looks for large files in Documents. It only looks; nothing moves until you say so.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Dustbunny looks for large files and old installers in Downloads. It only looks; nothing moves until you say so.</string>
</dict>
</plist>
PLIST

# Pick a certificate
pick_identity() {
  local ids; ids="$(security find-identity -v -p codesigning 2>/dev/null)"
  local id
  for kind in "Developer ID Application" "Apple Development"; do
    id="$(printf '%s\n' "$ids" | sed -n "s/.*\"\(${kind}: [^\"]*\)\".*/\1/p" | head -1)"
    if [[ -n "$id" ]]; then echo "$id"; return; fi
  done
  echo "-"
}
IDENTITY="${SIGN_IDENTITY:-$(pick_identity)}"

if [[ "$IDENTITY" == "-" ]]; then
  codesign --force --sign - "$APP"
  echo "Signed ad-hoc (no certificate). macOS will ask for folder access again after each rebuild."
else
  TIMESTAMP=(--timestamp)
  # Apple Development builds don't need Apple's timestamp server; skip it so offline builds work.
  [[ "$IDENTITY" == Apple\ Development* ]] && TIMESTAMP=(--timestamp=none)
  codesign --force --options runtime "${TIMESTAMP[@]}" \
    --entitlements Dustbunny.entitlements --sign "$IDENTITY" "$APP"
  echo "Signed with: $IDENTITY"
fi
codesign --verify --strict "$APP"
echo "Built $PWD/$APP (version $VERSION, build $BUILD_NUMBER)"
