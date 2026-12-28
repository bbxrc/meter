# Meter

A native macOS usage island for AI quota tracking. The compact pill shows the lowest remaining quota for up to four providers. Hover for the quota window and reset time. In **Gear → Provider layout**, pin providers to the pill and reorder the pill and cards independently. Open the island and use **+** to add a supported provider or **Refresh Usage** to check now. Click a provider to see its connection, rate limits, seven-day history, and optional low-quota notifications.

## Install

Download the latest Apple Silicon DMG from [GitHub Releases](https://github.com/bbxrc/meter/releases/latest). Open it, drag **Meter** into **Applications**, and open Meter there. Meter requires macOS 13 or later and appears as a gauge in the menu bar. Meter registers to open at login when you first launch it from Applications. Change this in **Widget settings → Launch at Login**.

The Apple Silicon release is signed with Developer ID and notarized by Apple. Install version 0.2.6 or newer from the DMG once to enable updates without GitHub CLI.

## Updates

Meter checks its public GitHub release channel at most once per day. Use **Check for Updates** in the menu bar or Widget settings to check immediately. An available update can be installed with **Install and Restart**.

Starting with 0.2.6, Meter checks and downloads updates directly over HTTPS. No GitHub account, GitHub CLI, or extra installation is required. Meter verifies the installer against GitHub’s SHA-256 digest and checks the downloaded app’s version, BOPO Creative Studio Developer ID signature, and Gatekeeper result. Downloads allow only GitHub’s HTTPS release hosts and have size and time limits. Install Meter in a writable Applications folder.

If an older Meter version cannot update because GitHub CLI is missing, install the 0.2.6 or newer DMG once. All subsequent updates work directly in Meter. Test the updater with `bash scripts/check-updates.sh`; add `--live` to check and install the latest public release into a temporary copy without changing `/Applications/Meter.app`.

## Build and open

Requires macOS 13 or later and Swift 5.9 or later.

```sh
./scripts/build-app.sh
open dist/Meter.app
```

Run `./scripts/build-dmg.sh` to build a universal development image. To build the signed Apple Silicon release, set `METER_SIGN_IDENTITY` to the Developer ID Application identity name or certificate hash and run `./scripts/build-dmg.sh --arm64`. Submit the resulting DMG with `xcrun notarytool submit` using a locally configured Keychain profile. Publish the image only after Apple accepts it, the stapled ticket validates, and Gatekeeper accepts both the DMG and the app it contains.

Meter uses Daymark’s local time palette, with a sky gradient and translucent panels. Use the pin in the expanded island or **Always on Top** in the gauge menu to control whether Meter floats above other windows. The gauge menu can also show, hide, or quit Meter.

Use the gear in the expanded island to choose its monitor, screen position, or compact pill orientation. Automatic orientation uses a vertical pill at the sides and a horizontal pill at the top or bottom center. Meter remembers these choices and uses the primary display while your selected monitor is disconnected. Set **Collapse after** to 1–600 seconds of inactivity (20 by default). The dashboard grows with the provider cards and scrolls if the cards exceed the available screen height.

## Usage sources

- **Codex** and **Claude** refresh from the signed-in local CLIs at launch, every five minutes, and on demand. Meter retries missing or old readings every minute, checks again after wake and network reconnection, and checks when you open a provider card. Background polling continues with the pill collapsed. Claude can also receive updates from a Claude Code status line configured with `./scripts/connect-claude.sh`.
- Provider sign-in belongs to each Mac. Meter reuses Claude Code’s local sign-in; it does not copy credentials between installations or sign into an account without the user. Missing sign-in and incompatible CLI versions have specific recovery messages. Old readings remain labeled as old until a successful request returns measured data.
- **Grok Bot** updates automatically from the signed-in desktop app’s local weekly quota cache. To get a new provider reading, open **Grok Bot → Settings → Usage**. Meter checks the cache every five seconds and when you click Refresh.
- **Gemini Antigravity, Gemini, Grok, and Cursor** read the local sign-in sources described below. **ChatGPT** awaits a separate verified quota source.

The countdown uses the provider’s reset timestamp. The update label reports when the provider reading was captured. Meter keeps up to seven days of observed quota history locally. Stale readings are marked after 15 minutes for Claude and Codex and 30 minutes for Grok Bot. Provider details keep the last observed values and show recent use when readings in the same quota window span 15 to 60 minutes.

### Claude on another Mac

Meter needs a signed-in Claude Code installation on each Mac. A Claude Desktop chat sign-in alone may not provide Claude Code subscription usage. If usage is unavailable, open Claude Code on that Mac, sign in, and confirm that `/usage` shows quota percentages. Meter displays a connection message when that check fails.

Meter discovers native, Homebrew, npm/NVM, VS Code, Cursor, and Claude Desktop CLI installations. It retries available copies and supplies their executable directories to the child process PATH so npm installations can locate Node. A custom `CLAUDE_CONFIG_DIR` must be available to Meter's process to select a nondefault Claude profile.

Run the portability regression check with `swiftc Sources/Meter/Quota.swift tests/claude-usage.swift -o /tmp/meter-claude-check && /tmp/meter-claude-check`.

### Additional automatic sources

- **Antigravity** runs the installed `agy` 1.1.11 or later structured quota report with the current CLI account. Start `agy` and sign in on this Mac before using Meter.
- **Gemini** reads Gemini CLI OAuth credentials from `~/.gemini/oauth_creds.json` and calls Google's Code Assist quota endpoint. Consumer accounts rejected by Google receive Antigravity migration guidance. This source measures Gemini CLI quotas.
- **Cursor** reads its local app session database read-only and fetches Cursor's usage summary. Encrypted sessions use Cursor's existing Safe Storage Keychain item when Meter already has permission. Background checks suppress authentication UI. No session token is persisted by Meter.
- **Grok** reads the official CLI's `~/.grok/auth.json` session and fetches its credit quota. Expired sessions require renewing the sign-in in Grok. Missing percentages remain unavailable.
- **ChatGPT** still requires a verified account-quota source. Its card remains unavailable until such a source is implemented.

Provider readers return setup errors through the provider cards and detail screens. Use `Meter.app/Contents/MacOS/Meter --check-provider gemini` (or `antigravity`, `cursor`, `grok`) for a diagnostic that prints only quota numbers or setup guidance.

Meter checks for newly available local provider sign-ins during refresh and enables each newly discovered provider once. Providers you explicitly turn off stay off. Run `./scripts/check-providers.sh` to check all provider parsers, session decoding, subprocess handling, and discovery with isolated fixtures.
