#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || (${1:-} != "" && ${1:-} != "--universal" && ${1:-} != "--arm64") ]]; then
    echo "Usage: $0 [--universal | --arm64]" >&2
    exit 2
fi
target=()
if [[ ${1:-} == "--arm64" && $(uname -m) != "arm64" ]]; then
    target=(--triple arm64-apple-macosx13.0)
fi
if [[ -n ${METER_BUILD_PATH:-} ]]; then
    target+=(--scratch-path "$METER_BUILD_PATH")
fi
swift build -c release ${target[@]+"${target[@]}"}
bin="$(swift build -c release ${target[@]+"${target[@]}"} --show-bin-path)"
bundle="$PWD/dist/Meter.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Assets/*.png "$bundle/Contents/Resources/"
cp Assets/Meter.icns "$bundle/Contents/Resources/"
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
    architectures=" $(lipo -archs "$bundle/Contents/MacOS/Meter") "
    if [[ "$architectures" != *" arm64 "* || "$architectures" != *" x86_64 "* ]]; then
        echo "Expected both arm64 and x86_64 slices, got:$architectures" >&2
        exit 1
    fi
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
    <key>CFBundleIconFile</key><string>Meter.icns</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.2.6</string>
    <key>CFBundleVersion</key><string>8</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
if [[ ${1:-} == "--arm64" ]]; then
    test "$(lipo -archs "$bundle/Contents/MacOS/Meter")" = arm64
fi
if [[ -n ${METER_SIGN_IDENTITY:-} ]]; then
    codesign --force --options runtime --timestamp --sign "$METER_SIGN_IDENTITY" "$bundle"
else
    codesign --force --sign - "$bundle"
fi
codesign --verify --strict "$bundle"
printf '%s\n' "$bundle"
