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
# The root helper (phase 35): its launchd label is also its signing identifier and XPC name.
HELPER_LABEL="${BUNDLE_ID}.helper"
grep -q "\"$HELPER_LABEL\"" Sources/DustbunnyHelperKit/HelperProtocol.swift \
  || { echo "HelperProtocol.swift doesn't name $HELPER_LABEL"; exit 1; }
# The helper's version (for its downgrade check) is compiled in and must be the app's.
grep -q "currentVersion = \"$VERSION\"" Sources/DustbunnyHelperKit/VersionRatchet.swift \
  || { echo "Set VersionRatchet.currentVersion to $VERSION (docs/RELEASING.md step 1)"; exit 1; }
# "Uninstall with Dustbunny" in Finder (phase 29): NSMessage in Info.plist, below, names this method.
grep -q "@objc func uninstallApp(" Sources/Dustbunny/FinderService.swift \
  || { echo "FinderService.swift has no uninstallApp for the service in Info.plist"; exit 1; }

ARCH_ARGS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then ARCH_ARGS=(--arch arm64 --arch x86_64); fi

swift build -c release ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"}
BIN_DIR="$(swift build -c release ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} --show-bin-path)"
BIN="$BIN_DIR/Dustbunny"

APP="build/Dustbunny.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers" "$APP/Contents/Library/LaunchDaemons"
cp "$BIN" "$APP/Contents/MacOS/Dustbunny"
# The helper carries the app's name, so people recognise it in Login Items and Activity Monitor. Nothing starts it
# until the app registers it and an administrator approves it in System Settings.
cp "$BIN_DIR/DustbunnyHelper" "$APP/Contents/Helpers/Dustbunny"
cat > "$APP/Contents/Library/LaunchDaemons/${HELPER_LABEL}.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${HELPER_LABEL}</string>
  <key>BundleProgram</key><string>Contents/Helpers/Dustbunny</string>
  <key>MachServices</key><dict><key>${HELPER_LABEL}</key><true/></dict>
  <key>AssociatedBundleIdentifiers</key><string>${BUNDLE_ID}</string>
</dict>
</plist>
PLIST

# App icon, drawn by the app itself
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET" build/icon-1024.png && mkdir -p "$ICONSET"
"$BIN" --render-icon build/icon-1024.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Third-party notices travel with the app: BSD 3-Clause asks for its notice in binary copies. The license files go
# in Resources/ThirdParty, and Credits.rtf, which the standard About window shows, carries the same text.
mkdir -p "$APP/Contents/Resources/ThirdParty"
cp ThirdParty/*.txt "$APP/Contents/Resources/ThirdParty/"
{
  printf 'Temperature reading in Dustbunny is based on freedomtan/sensors by Koan-Sin Tan '
  printf '(https://github.com/freedomtan/sensors), used under the BSD 3-Clause License:\n\n'
  cat ThirdParty/freedomtan-sensors-LICENSE.txt
} > build/Credits.txt
textutil -convert rtf -fontsize 11 -output "$APP/Contents/Resources/Credits.rtf" build/Credits.txt
grep -q "Koan-Sin Tan" "$APP/Contents/Resources/Credits.rtf" \
  || { echo "Credits.rtf is missing the freedomtan/sensors notice"; exit 1; }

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
  <key>NSServices</key>
  <array>
    <dict>
      <key>NSMessage</key><string>uninstallApp</string>
      <key>NSPortName</key><string>Dustbunny</string>
      <key>NSMenuItem</key><dict><key>default</key><string>Uninstall with Dustbunny</string></dict>
      <key>NSSendFileTypes</key><array><string>com.apple.application-bundle</string></array>
      <key>NSRequiredContext</key><dict><key>NSApplicationIdentifier</key><string>com.apple.finder</string></dict>
    </dict>
  </array>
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

# The helper is signed first, on its own (identifier = its label, hardened runtime, no entitlements), then the app
# around it. It serves only when both carry the same team's Developer ID.
HELPER="$APP/Contents/Helpers/Dustbunny"
if [[ "$IDENTITY" == "-" ]]; then
  codesign --force --sign - --identifier "$HELPER_LABEL" "$HELPER"
  codesign --force --sign - "$APP"
  echo "Signed ad-hoc (no certificate). macOS will ask for folder access again after each rebuild."
else
  TIMESTAMP=(--timestamp)
  # Apple Development builds don't need Apple's timestamp server; skip it so offline builds work.
  [[ "$IDENTITY" == Apple\ Development* ]] && TIMESTAMP=(--timestamp=none)
  codesign --force --options runtime "${TIMESTAMP[@]}" --identifier "$HELPER_LABEL" --sign "$IDENTITY" "$HELPER"
  codesign --force --options runtime "${TIMESTAMP[@]}" \
    --entitlements Dustbunny.entitlements --sign "$IDENTITY" "$APP"
  echo "Signed with: ${IDENTITY%% (*}"
fi
codesign --verify --strict --deep "$APP"
echo "Built $PWD/$APP (version $VERSION, build $BUILD_NUMBER)"
