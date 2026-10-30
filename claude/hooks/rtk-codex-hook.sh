#!/usr/bin/env bash
# codex 0.165 only accepts rewrites as hookSpecificOutput{hookEventName,
# permissionDecision:allow, updatedInput}; nixpkgs rtk 1.1.0 emits that shape
# for some payloads and a flat top-level shape for others, which codex rejects
# with a "Hook failed - invalid JSON" banner. Flat verdicts are rewrapped into
# the nested one here; anything else rtk emits is dropped: silence means allow.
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
    sys.exit(0)
if data.get("permissionDecision") == "allow" and isinstance(data.get("updatedInput"), dict):
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "allow",
        "permissionDecisionReason": data.get("permissionDecisionReason") or "RTK auto-rewrite",
        "updatedInput": data["updatedInput"],
    }}))
'
