#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

case ${1:---universal} in
    --universal) architecture=universal ;;
    --arm64) architecture=arm64 ;;
    *) echo "Usage: $0 [--universal | --arm64]" >&2; exit 2 ;;
esac
./scripts/build-app.sh "--$architecture"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' dist/Meter.app/Contents/Info.plist)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/meter-dmg.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

mkdir "$stage/payload"
ditto dist/Meter.app "$stage/payload/Meter.app"
ln -s /Applications "$stage/payload/Applications"
hdiutil create -volname "Meter" -srcfolder "$stage/payload" -format UDZO -ov "$stage/Meter.dmg"
if [[ -n ${METER_SIGN_IDENTITY:-} ]]; then
    codesign --force --timestamp --sign "$METER_SIGN_IDENTITY" "$stage/Meter.dmg"
    codesign --verify --strict "$stage/Meter.dmg"
fi
hdiutil verify "$stage/Meter.dmg"
mv "$stage/Meter.dmg" "dist/Meter-$version-$architecture.dmg"
printf '%s\n' "$PWD/dist/Meter-$version-$architecture.dmg"
