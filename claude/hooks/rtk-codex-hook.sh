#!/usr/bin/env bash
# codex wants updatedInput beside a top-level permissionDecision:allow, while
# nixpkgs rtk nests both inside hookSpecificOutput - reshaped here until the
# nixpkgs rtk ships the codex-native output shape. Anything rtk emits that is
# not a recognizable verdict is dropped: silence means allow, garbage means a
# "Hook failed - invalid JSON" banner in every codex pane.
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
if isinstance(nested, dict) and isinstance(nested.get("updatedInput"), dict):
    print(json.dumps({
        "permissionDecision": nested.get("permissionDecision") or "allow",
        "permissionDecisionReason": nested.get("permissionDecisionReason") or "RTK auto-rewrite",
        "updatedInput": nested["updatedInput"],
    }))
    sys.exit(0)
if data.get("permissionDecision") == "allow" and isinstance(data.get("updatedInput"), dict):
    sys.stdout.write(raw)
'
