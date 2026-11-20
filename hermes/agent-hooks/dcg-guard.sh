#!/usr/bin/env bash
# Hermes pre_tool_call hook for its `terminal` tool, registered fail_closed in
# nix/hermes.nix. Exit 2 blocks, and stderr is the reason the model sees.
# dcg only judges Claude Code's Bash payload, so the command is re-wrapped in
# that shape. `dcg hook` rather than bare `dcg`: the latter rewrites
# claude/settings.json to a store path a later nix GC breaks. --batch because
# plain hook mode signals allow by printing nothing, which a crash also does

set -uo pipefail

PATH="$HOME/.nix-profile/bin:$HOME/.local/bin:$PATH"

GUARD_TIMEOUT=5

deny() {
  printf 'dcg-guard: %s\n' "$1" >&2
  exit 2
}

input=$(cat) || deny "could not read hook input"
[ -n "$input" ] || deny "empty hook input"

command -v dcg >/dev/null 2>&1 || deny "dcg not on PATH"
command -v jq >/dev/null 2>&1 || deny "jq not on PATH, cannot validate verdict"
command -v timeout >/dev/null 2>&1 || deny "timeout not on PATH"

cmd=$(printf '%s' "$input" | jq -er '.tool_input.command | strings') || deny "no command in hook input"

directory_verdict=$(printf '%s' "$input" | jq -c '{tool_input}' | bash "$HOME/.claude/hooks/no-cd-prefix.sh" --native-dir) || deny "working-directory guard failed"
if [ -n "$directory_verdict" ]; then
  reason=$(printf '%s' "$directory_verdict" | jq -r '.hookSpecificOutput.permissionDecisionReason')
  deny "$reason"
fi

verdict=$(jq -cn --arg c "$cmd" '{tool_name: "Bash", tool_input: {command: $c}}' |
  timeout "$GUARD_TIMEOUT" dcg hook --batch 2>/dev/null)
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
