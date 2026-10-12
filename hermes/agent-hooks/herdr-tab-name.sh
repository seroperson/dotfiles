#!/bin/sh
# Hermes pre_llm_call hook: names the herdr tab or pane after a session's first
# prompt, as pi and zcode do - hermes sets no terminal title for
# claude/hooks/herdr-tab-name.sh to copy. Must print nothing: pre_llm_call
# stdout is injected into the user message

[ "${HERDR_ENV:-}" = "1" ] || exit 0
[ -n "${HERDR_PANE_ID:-}" ] || exit 0

PATH="$HOME/.nix-profile/bin:$PATH"
command -v jq >/dev/null 2>&1 || exit 0

# delegated subagents run their own first turn under platform "subagent"
label=$(jq -r '
  .extra
  | select(.is_first_turn == true and (.platform == "cli" or .platform == "tui"))
  | .user_message | strings
  | split("\n")[0] | gsub("\\s+"; " ") | sub("^[#*>/ -]+"; "") | sub(" +$"; "")
  | .[:60]
' 2>/dev/null)

[ -n "$label" ] && sh "${HERDR_TAB_NAME_HOOK:-$HOME/.claude/hooks/herdr-tab-name.sh}" "$label" >/dev/null 2>&1
exit 0
