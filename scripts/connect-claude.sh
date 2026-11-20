#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
meter="/Applications/Meter.app/Contents/MacOS/Meter"
if [[ ! -x "$meter" ]]; then meter="$HOME/Applications/Meter.app/Contents/MacOS/Meter"; fi
if [[ ! -x "$meter" ]]; then meter="$PWD/dist/Meter.app/Contents/MacOS/Meter"; fi
if [[ ! -x "$meter" ]]; then
    echo "Build Meter before connecting Claude Code." >&2
    exit 1
fi
python3 - "$meter" <<'PY'
import json
import os
from pathlib import Path
import shlex
import sys
import tempfile

path = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude") / "settings.json"
command = shlex.quote(sys.argv[1]) + " --claude-status"
try:
    settings = json.loads(path.read_text()) if path.exists() else {}
except (OSError, ValueError) as error:
    sys.exit(f"Could not read Claude Code settings: {error}")
if not isinstance(settings, dict):
    sys.exit("Claude Code settings must be a JSON object.")
status = {"type": "command", "command": command}
if settings.get("statusLine") == status:
    print("Meter is already connected to Claude Code.")
    sys.exit(0)
if "statusLine" in settings:
    sys.exit("Claude Code already has a status line. Keep it and pipe a copy of its stdin to " + command)
settings["statusLine"] = status
path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as temp:
    temp_path = Path(temp.name)
    try:
        json.dump(settings, temp, indent=2)
        temp.write("\n")
        temp.flush()
        temp_path.replace(path)
    finally:
        temp_path.unlink(missing_ok=True)
print("Meter is connected. Start or restart Claude Code and wait for its first response.")
PY
