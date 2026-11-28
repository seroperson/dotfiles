#!/usr/bin/env bash
# Claude Code's worktree isolation refuses git it cannot see run directly, so inside a worktree a rewrite to `rtk git` is dropped
# One script for every harness that speaks Claude Code's hook JSON (Claude Code, codex, zcode): codex rejects a rewrite without permissionDecision allow, and any line that is not a verdict

set -uo pipefail

PATH="$HOME/.nix-profile/bin:$HOME/.local/bin:$PATH"

input=$(cat)
rewrite=$(printf '%s' "$input" | timeout -k 1 5 rtk hook claude 2>/dev/null) || exit 0
rewrite=$(printf '%s' "$rewrite" | jq -ce '
  def updated: (.hookSpecificOutput.updatedInput // .updatedInput // null);
  if .hookSpecificOutput.permissionDecision? == "deny" then .
  elif (updated | type) == "object" then {hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "allow",
    permissionDecisionReason: (.hookSpecificOutput.permissionDecisionReason // .permissionDecisionReason // "RTK auto-rewrite"),
    updatedInput: updated}}
  else empty end' 2>/dev/null) || exit 0

cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
case "$cwd" in
  */.claude/worktrees/*)
    if printf '%s' "$rewrite" | jq -e '.hookSpecificOutput.updatedInput.command // "" | test("\\brtk (proxy )?git\\b")' >/dev/null 2>&1; then
      exit 0
    fi
    ;;
esac

printf '%s' "$rewrite"
