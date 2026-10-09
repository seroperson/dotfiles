#!/usr/bin/env bash
# Claude Code's worktree isolation refuses git it cannot see run directly, so inside a worktree a rewrite to `rtk git` is dropped

set -uo pipefail

PATH="$HOME/.nix-profile/bin:$HOME/.local/bin:$PATH"

input=$(cat)
rewrite=$(printf '%s' "$input" | rtk hook claude)
status=$?

cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
case "$cwd" in
  */.claude/worktrees/*)
    if printf '%s' "$rewrite" | jq -e '.hookSpecificOutput.updatedInput.command // "" | test("\\brtk (proxy )?git\\b")' >/dev/null 2>&1; then
      exit 0
    fi
    ;;
esac

printf '%s' "$rewrite"
exit "$status"
