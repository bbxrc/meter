# Meter

A native macOS usage island for AI quota tracking. The compact pill shows the lowest remaining quota for up to four providers. Hover for the quota window and reset time. In **Gear → Provider layout**, pin providers to the pill and reorder the pill and cards independently. Open the island and use **+** to add a supported provider or **Refresh Usage** to check now. Click a provider to see its connection, rate limits, seven-day history, and optional low-quota notifications.

## Install

Download `Meter-0.2.1-universal.dmg` from the GitHub release. Open it, drag **Meter** into **Applications**, and launch Meter from there. The build supports Apple silicon and Intel Macs running macOS 13 or later. The app appears as a gauge in the menu bar.

This build is ad hoc signed and is not notarized. macOS Gatekeeper may block a downloaded copy.

## Updates

Install version 0.2.0 or later from the DMG to enable in-app updates. Meter checks its private GitHub release channel at most once per day. Use **Check for Updates** in the menu bar or Widget settings to check immediately. An available update can be installed with **Install and Restart**.

Update checks require [GitHub CLI](https://cli.github.com/) signed in to GitHub with read access to `bbxrc/meter`. Meter uses that existing login, verifies the installer against GitHub’s SHA-256 digest, and checks the downloaded app’s code signature, bundle identifier, and version before replacing the app. Install Meter in a writable Applications folder.

## Build and open

Requires macOS 13 or later and Swift 5.9 or later.

```sh
./scripts/build-app.sh
open dist/Meter.app
```

Run `./scripts/build-dmg.sh` to build the universal disk image in `dist/`.

Meter uses Daymark’s local time palette, with a sky gradient and translucent panels. Use the pin in the expanded island or **Always on Top** in the gauge menu to control whether Meter floats above other windows. The gauge menu can also show, hide, or quit Meter.

Use the gear in the expanded island to choose its monitor, screen position, or compact pill orientation. Automatic orientation uses a vertical pill at the sides and a horizontal pill at the top or bottom center. Meter remembers these choices and uses the primary display while your selected monitor is disconnected. Set **Collapse after** to 1–600 seconds of inactivity (20 by default). The dashboard grows with the provider cards and scrolls if the cards exceed the available screen height.

## Usage sources

- **Codex** and **Claude** refresh from the signed-in local CLIs at launch, every five minutes, and on demand. Claude can also receive updates from a Claude Code status line configured with `./scripts/connect-claude.sh`.
- **Grok Bot** updates automatically from the signed-in desktop app’s local weekly quota cache. To get a new provider reading, open **Grok Bot → Settings → Usage**. Meter checks the cache every five seconds and when you click Refresh.
- **Gemini Antigravity, Gemini, Grok, Cursor, and ChatGPT** appear in the provider list as unavailable for automatic connection. Grok Bot and Codex have their own entries.

The countdown uses the provider’s reset timestamp. The update label reports when the provider reading was captured. Meter keeps up to seven days of observed quota history locally. Stale readings are marked after 15 minutes for Claude and Codex and 30 minutes for Grok Bot. Provider details keep the last observed values and show recent use when readings in the same quota window span 15 to 60 minutes.
