#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || (${1:-} != "" && ${1:-} != "--universal") ]]; then
    echo "Usage: $0 [--universal]" >&2
    exit 2
fi
swift build -c release
bin="$(swift build -c release --show-bin-path)"
bundle="$PWD/dist/Meter.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Assets/*.png "$bundle/Contents/Resources/"
if [[ ${1:-} == "--universal" ]]; then
    if [[ $(uname -m) == "arm64" ]]; then
        other_arch=x86_64
    else
        other_arch=arm64
    fi
    other=(--triple "$other_arch-apple-macosx13.0" --scratch-path ".build/$other_arch")
    swift build -c release "${other[@]}"
    other_bin="$(swift build -c release "${other[@]}" --show-bin-path)"
    lipo -create "$bin/Meter" "$other_bin/Meter" -output "$bundle/Contents/MacOS/Meter"
    lipo "$bundle/Contents/MacOS/Meter" -verify_arch arm64 x86_64
else
    cp "$bin/Meter" "$bundle/Contents/MacOS/Meter"
fi
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Meter</string>
    <key>CFBundleIdentifier</key><string>local.meter.app</string>
    <key>CFBundleName</key><string>Meter</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
printf '%s\n' "$bundle"
