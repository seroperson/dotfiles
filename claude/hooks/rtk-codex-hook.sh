#!/usr/bin/env bash
set -uo pipefail

RTK="$HOME/.nix-profile/bin/rtk"

# Codex's Bash hooks use the Claude payload shape
out=$("$RTK" hook claude 2>/dev/null) || exit 0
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
    if "updatedInput" in nested:
        if not isinstance(nested["updatedInput"], dict) or nested.get("permissionDecision") not in (None, "allow"):
            sys.exit(0)
        nested["permissionDecision"] = "allow"
    print(json.dumps(data))
    sys.exit(0)
if data.get("permissionDecision") == "allow" and isinstance(data.get("updatedInput"), dict):
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "allow",
        "permissionDecisionReason": data.get("permissionDecisionReason") or "RTK auto-rewrite",
        "updatedInput": data["updatedInput"],
    }}))
'
