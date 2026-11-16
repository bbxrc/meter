#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build-app.sh --universal
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' dist/Meter.app/Contents/Info.plist)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/meter-dmg.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

mkdir "$stage/payload"
ditto dist/Meter.app "$stage/payload/Meter.app"
ln -s /Applications "$stage/payload/Applications"
hdiutil create -volname "Meter" -srcfolder "$stage/payload" -format UDZO -ov "$stage/Meter.dmg"
hdiutil verify "$stage/Meter.dmg"
mv "$stage/Meter.dmg" "dist/Meter-$version-universal.dmg"
printf '%s\n' "$PWD/dist/Meter-$version-universal.dmg"
