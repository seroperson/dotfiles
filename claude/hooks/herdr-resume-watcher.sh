#!/usr/bin/env bash
# codex 0.165 runs no hooks in resumed sessions, so `codex resume <id>` panes
# never self-map. This watcher reads the resume id straight from each codex
# process cmdline and its pane from the process env, then reports to herdr.
set -u

SOCK="${HERDR_SOCKET_PATH:-$HOME/.config/herdr/herdr.sock}"
report="$HOME/.codex/herdr-agent-state.sh"

for proc in /proc/[0-9]*; do
  cmd=$(tr '\0' ' ' 2>/dev/null < "$proc/cmdline") || continue
  case "$cmd" in
    *codex\ resume\ *|*codex\ fork\ *) ;;
    *) continue ;;
  esac
  session=$(printf '%s' "$cmd" | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1)
  [ -n "$session" ] || continue
  pane=$(tr '\0' '\n' 2>/dev/null < "$proc/environ" | sed -n 's/^HERDR_PANE_ID=//p')
  [ -n "$pane" ] || continue
  mapped=$(herdr pane get "$pane" 2>/dev/null | grep -oE '"value": "[0-9a-f-]{36}"' | head -1 | grep -oE '[0-9a-f-]{36}')
  [ "$mapped" = "$session" ] || HERDR_ENV=1 HERDR_PANE_ID="$pane" HERDR_SOCKET_PATH="$SOCK" \
    /bin/sh "$report" session <<< "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"$session\"}" >/dev/null 2>&1
done

HERDR_ENV=1 /bin/sh "$HOME/.claude/hooks/herdr-tab-name.sh" --auto >/dev/null 2>&1
