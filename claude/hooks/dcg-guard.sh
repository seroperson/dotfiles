#!/usr/bin/env bash
# Claude Code treats a hook timeout, a missing binary, a crash and malformed
# JSON as non-blocking, and dcg's own default for unparseable input is allow -
# so every uncertain branch here becomes an explicit exit 2, the one signal
# that blocks unconditionally.
# `dcg hook` rather than bare `dcg`: the latter rewrites settings.json to a raw
# store path on every run, which a later nix GC turns into a broken hook
# --batch: plain hook mode signals allow by printing nothing, which a crash also does

set -uo pipefail

PATH="$HOME/.nix-profile/bin:$HOME/.local/bin:$PATH"

GUARD_TIMEOUT=5

deny() {
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"dcg-guard: %s"}}\n' "$1"
  exit 2
}

input=$(cat) || deny "could not read hook input"
[ -n "$input" ] || deny "empty hook input"

command -v dcg >/dev/null 2>&1 || deny "dcg not on PATH"
command -v jq >/dev/null 2>&1 || deny "jq not on PATH, cannot validate verdict"
command -v timeout >/dev/null 2>&1 || deny "timeout not on PATH"

verdict=$(printf '%s' "$input" | jq -c . | timeout "$GUARD_TIMEOUT" dcg hook --batch 2>/dev/null)
status=$?
[ "$status" -eq 124 ] && deny "dcg timed out after ${GUARD_TIMEOUT}s"

decision=$(printf '%s' "$verdict" | jq -r '.decision // empty' 2>/dev/null)

case "$decision" in
  allow) exit 0 ;;
  deny)
    rule=$(printf '%s' "$verdict" | jq -r '.rule_id // "unknown rule"' 2>/dev/null)
    deny "blocked by $rule - run 'dcg explain' for detail"
    ;;
  *) deny "dcg returned no usable decision" ;;
esac
