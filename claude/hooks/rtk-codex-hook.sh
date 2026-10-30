#!/usr/bin/env bash
# rtk emits the codex-native verdict (hookSpecificOutput with
# permissionDecision:allow + updatedInput - the one rewrite shape
# parse_pre_tool_use accepts). Codex rejects malformed stdout with a
# "Hook failed - invalid JSON" banner, so anything rtk emits that is not
# that verdict is dropped here: silence means allow.
set -uo pipefail

RTK="$HOME/.nix-profile/bin/rtk"

out=$("$RTK" hook codex 2>/dev/null) || exit 0
[ -n "$out" ] || exit 0

printf '%s' "$out" | python3 -c '
import json, sys

raw = sys.stdin.read()
try:
    data = json.loads(raw)
except ValueError:
    sys.exit(0)
if not isinstance(data, dict):
    sys.exit(0)
nested = data.get("hookSpecificOutput")
if isinstance(nested, dict) and nested.get("hookEventName") == "PreToolUse":
    sys.stdout.write(raw)
'
