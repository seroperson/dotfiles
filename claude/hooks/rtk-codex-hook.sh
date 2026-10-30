#!/usr/bin/env bash
# codex wants updatedInput beside a top-level permissionDecision:allow, while
# nixpkgs rtk nests both inside hookSpecificOutput - reshaped here until the
# nixpkgs rtk ships the codex-native output shape
set -euo pipefail

RTK="$HOME/.nix-profile/bin/rtk"

out=$("$RTK" hook codex)
[ -n "$out" ] || exit 0

printf '%s' "$out" | python3 -c '
import json, sys

raw = sys.stdin.read()
try:
    data = json.loads(raw)
except ValueError:
    sys.stdout.write(raw)
    sys.exit(0)
nested = data.get("hookSpecificOutput") or {}
if "updatedInput" in nested and "updatedInput" not in data:
    print(json.dumps({
        "permissionDecision": nested.get("permissionDecision") or "allow",
        "permissionDecisionReason": nested.get("permissionDecisionReason") or "RTK auto-rewrite",
        "updatedInput": nested["updatedInput"],
    }))
else:
    sys.stdout.write(raw)
'
