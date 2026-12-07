#!/bin/bash
# Builds a fake home folder full of believable clutter, for README screenshots.
# Files are APFS clones of one 64 MB file, so ~30 GB of "clutter" takes almost no real disk space.
#
#   scripts/demo-home.sh /tmp/screens/dusty
#   CFFIXED_USER_HOME=/tmp/screens/dusty build/Dustbunny.app/Contents/MacOS/Dustbunny -AppleLocale en_US -AppleLanguages '(en)'
#
# The folder's last name shows in the Space Map, so pick a friendly one. Never point the app at your real
# home for screenshots. Unused Apps still lists the apps in /Applications; keep that screen out of shots.
set -euo pipefail

home="${1:?usage: scripts/demo-home.sh <new folder>}"
if [ -e "$home" ]; then echo "$home already exists; pick a new folder" >&2; exit 1; fi
mkdir -p "$home"
cd "$home"

base="$(mktemp -t dustbunny-demo)"
trap 'rm -f "$base"' EXIT
dd if=/dev/zero of="$base" bs=1m count=64 2>/dev/null

# fill <folder> <count>: put <count> 64 MB clones into <folder>
fill() { mkdir -p "$1"; for i in $(seq 1 "$2"); do cp -c "$base" "$1/blob$i.bin"; done; }

fill "Library/Caches/com.spotify.client" 13
fill "Library/Caches/com.google.Chrome" 19
fill "Library/Caches/com.figma.Desktop" 6
fill "Library/Caches/Homebrew" 10
fill "Library/Caches/com.tinyspeck.slackmacgap" 5
fill "Library/Logs/DiagnosticReports" 1
fill "Library/Logs/zoom.us" 2
fill "Library/Developer/Xcode/DerivedData/WeatherApp-bxkqzrd" 38
fill "Library/Developer/Xcode/DerivedData/Budgetly-fhwpqa" 17
fill "Library/Developer/Xcode/iOS DeviceSupport/iPhone16,1 18.2 (22C152)" 45
fill "Library/Developer/CoreSimulator/Caches" 31
fill ".npm/_cacache" 14
fill ".gradle/caches" 24
fill ".cache/huggingface/hub" 66
fill ".cache/whisper" 23
fill ".ollama/models" 110
for v in v18.20.4 v20.17.0 v22.11.0; do fill ".nvm/versions/node/$v" 3; done
mkdir -p .nvm/alias && echo "v22.11.0" > .nvm/alias/default

for p in landing-page old-dashboard hackathon-2025; do
  mkdir -p "Projects/$p"
  echo "{\"name\":\"$p\"}" > "Projects/$p/package.json"
  fill "Projects/$p/node_modules" 7
done
fill "Projects/old-dashboard/.next" 4
find Projects -exec touch -t 202607010900 {} +

mkdir -p Downloads
for f in Figma-125.4.dmg zoomusInstaller.pkg Docker-4.34.dmg screen-recording-2026-05.mov; do cp -c "$base" "Downloads/$f"; done
touch -t 202605010900 Downloads/*

mkdir -p Documents Desktop Pictures Music Movies .Trash
echo "Demo home ready: $home"
