#!/bin/bash
# Compila l'app e la mette in dist/Meeting Recorder.app
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
app="dist/Meeting Recorder.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/MeetingRecorder "$app/Contents/MacOS/"
cp Resources/Info.plist Resources/AppIcon.icns "$app/Contents/"
mv "$app/Contents/AppIcon.icns" "$app/Contents/Resources/"
cp CHANGELOG.md "$app/Contents/Resources/"
version=$(tr -d '[:space:]' < VERSION)
build=$(git rev-list --count HEAD 2>/dev/null || echo 1)
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" -c "Set :CFBundleVersion $build" "$app/Contents/Info.plist"
for b in .build/release/*.bundle; do [ -e "$b" ] && cp -R "$b" "$app/Contents/Resources/"; done
codesign --force --sign - "$app"
echo "Creata: $app (versione $version)"
