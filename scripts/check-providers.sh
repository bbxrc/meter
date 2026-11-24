#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/meter-provider-checks.XXXXXX")"
trap 'rmdir "$work" 2>/dev/null || true' EXIT
for check in claude-usage antigravity-usage gemini-usage account-usage provider-connections provider-discovery; do
    swiftc Sources/Meter/Quota.swift Sources/Meter/AntigravityUsage.swift Sources/Meter/GeminiUsage.swift         Sources/Meter/AccountUsage.swift Sources/Meter/CursorSession.swift Sources/Meter/ProviderDiscovery.swift         "tests/$check.swift" -o "$work/$check"
    "$work/$check"
    /bin/rm "$work/$check"
done
