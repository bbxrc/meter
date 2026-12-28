#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/meter-update-checks.XXXXXX")"
trap 'rm -rf "$work"' EXIT
swiftc Sources/Meter/CloudUpdates.swift tests/cloud-updates.swift -o "$work/check-updates"
# An empty home, no Homebrew PATH and invalid token demonstrate that the updater
# uses neither GitHub CLI nor an existing GitHub account.
mkdir "$work/home"
env HOME="$work/home" PATH=/usr/bin:/bin GH_TOKEN=unused-invalid-token GITHUB_TOKEN=unused-invalid-token \
    "$work/check-updates" "$@"
