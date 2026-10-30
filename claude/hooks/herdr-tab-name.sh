#!/bin/sh
# Label the agent's herdr sidebar row: its git worktree, else its session name, else its own title

# Self-check: sh herdr-tab-name.sh --test
if [ "${1:-}" = "--test" ]; then
  # No herdr server here, so only the argument-free failure paths are checked:
  # every mode must stay quiet and change nothing without a socket.
  fail=0
  for mode in "" "--auto" "--all"; do
    out=$(HERDR_SOCKET_PATH= sh "$0" $mode </dev/null 2>&1) && rc=0 || rc=$?
    if [ "$rc" = 0 ] && [ -z "$out" ]; then echo "  ok   no socket, ${mode:-per-pane} is a silent no-op"
    else echo "  FAIL no socket, ${mode:-per-pane} (rc=$rc, out='$out')"; fail=1; fi
  done
  exit $fail
fi

# --all (prefix+u in herdr/config.toml) re-labels every agent pane, e.g. after a /rename no hook announces
# --auto (the herdr/sysstats.sh tab-bar tick) is the same sweep, skipping panes
# whose label already matches, so a /rename lands within one tick
if [ "${1:-}" = "--all" ] || [ "${1:-}" = "--auto" ]; then
  us=$(printf '\037')
  herdr pane list 2>/dev/null |
    jq -r '.result.panes[] | select(.agent) | [.pane_id, .agent, .foreground_cwd // "", .agent_session.value // "", .title // ""] | join("\u001f")' | {
      while IFS=$us read -r id agent cwd session title; do
        (
          case $agent in
            claude)
              title=""
              transcript=$(find "$HOME/.claude/projects" -maxdepth 2 -name "$session.jsonl" 2>/dev/null | head -n 1)
              ;;
            # herdr tracks a pi or omp session by its file, which records /name and /rename too
            pi | omp) transcript=$session ;;
            # codex records /rename in its sqlite thread store, not the rollout
            codex) title=""; transcript="" ;;
            *) transcript="" ;;
          esac
          # other agents keep their in-process label unless a worktree or session name outranks it
          [ "$agent" = claude ] || [ "$agent" = codex ] || [ -n "$title" ] || exit 0
          jq -nc --arg cwd "$cwd" --arg transcript "$transcript" --arg title "$title" --arg sid "$session" \
            '{cwd: $cwd, transcript_path: $transcript, title: $title, session_id: $sid}' |
            HERDR_ENV=1 HERDR_PANE_ID=$id HERDR_TAB_NAME_MODE=$1 sh "$0" ${title:+"$title"}
        ) &
      done
      wait
    }
  [ "$1" = "--all" ] && herdr notification show "Agent labels refreshed" >/dev/null 2>&1
  exit 0
fi

[ "${HERDR_ENV:-}" = "1" ] || exit 0
[ -n "${HERDR_PANE_ID:-}" ] || exit 0

# empty for zcode and hermes, which consume their own payload before calling in
payload=$(cat)
pane=$(herdr pane get "$HERDR_PANE_ID" 2>/dev/null) || exit 0
agent=$(printf '%s' "$pane" | jq -r '.result.pane.agent // empty')

cwd=$(printf '%s' "$payload" | jq -r '.cwd // empty' 2>/dev/null)
[ -n "$cwd" ] || cwd=$(printf '%s' "$pane" | jq -r '.result.pane.foreground_cwd // empty')
transcript=$(printf '%s' "$payload" | jq -r '.transcript_path // empty' 2>/dev/null)
current=$(printf '%s' "$payload" | jq -r '.title // empty' 2>/dev/null)
session_id=$(printf '%s' "$payload" | jq -r '.session_id // empty' 2>/dev/null)
# the sidebar's $context token is usagebar's (its codex provider reads the
# rollouts itself); publishing here too made the row blink between two windows

worktree() {
  git -C "$1" rev-parse --path-format=absolute --git-dir --git-common-dir --show-toplevel 2>/dev/null | {
    read -r dir; read -r common; read -r top
    [ -n "$top" ] && [ "$dir" != "$common" ] && basename "$top"
  }
}

title=""
[ -n "$cwd" ] && title=$(worktree "$cwd")
# the tick runs every few seconds: a label that already matches needs no
# transcript read and no report
if [ "$HERDR_TAB_NAME_MODE" = "--auto" ] && [ -n "$title" ] && [ "$title" = "$current" ]; then exit 0; fi
if [ -z "$title" ] && [ -f "$transcript" ]; then
  # Claude's /rename lands as custom-title, pi's /name as session_info, omp's /rename as title_change
  # -a: long transcripts carry NUL bytes, grep would say "binary file matches"
  title=$(grep -a -E '^\{"type":"(custom-title|session_info|title_change)"' "$transcript" 2>/dev/null | tail -n 1 | jq -r '.customTitle // .name // .title // empty')
fi
if [ -z "$title" ] && [ "$agent" = codex ]; then
  # codex keeps /rename in its sqlite thread store; only explicit names count,
  # its auto-title still falls through to the terminal title below
  case $session_id in
    "" | *"'"* | *'"'*) ;;
    *)
      [ -f "$HOME/.codex/state_5.sqlite" ] && command -v sqlite3 >/dev/null 2>&1 &&
        title=$(sqlite3 -readonly "$HOME/.codex/state_5.sqlite" \
          "SELECT name FROM threads WHERE id='$session_id' AND name != ''" 2>/dev/null)
      ;;
  esac
fi
if [ -z "$title" ] && [ -n "${1:-}" ]; then
  # explicit title, for agents that publish no terminal title of their own
  # (zcode/hooks/herdr.sh derives one from the session's first prompt)
  title=$1
elif [ -z "$title" ] && [ "$agent" != codex ]; then
  # codex is excluded: its titles churn per turn and a reused pane inherits
  # the dead session's title, so codex labels come only from worktree or sqlite
  # herdr only strips the ✳ prefix, so the ◐/◑ spinner glyphs still come through
  title=$(printf '%s' "$pane" | jq -r '(.result.pane.terminal_title_stripped // empty) | sub("^[^[:alnum:]]+"; "")')
  # Claude's title before it has named the session, which would claim the tab for good
  [ "$title" = "Claude Code" ] && title=""
fi
[ -n "$title" ] || exit 0
if [ "$HERDR_TAB_NAME_MODE" = "--auto" ] && [ "$title" = "$current" ]; then exit 0; fi

# scoped to the agent, so herdr drops it on exit instead of leaving it on the shell's pane border
[ -n "$agent" ] && herdr pane report-metadata "$HERDR_PANE_ID" --source herdr-tab-name --agent "$agent" --title "$title" >/dev/null 2>&1

tab=$(printf '%s' "$pane" | jq -r '.result.pane.tab_id // empty')
[ -n "$tab" ] || exit 0
# a fresh tab's default label is its ordinal in the workspace ("3"), not its
# public number, so "label == number" misses - any purely numeric label is a
# default one and therefore unclaimed
tabinfo=$(herdr tab get "$tab" 2>/dev/null) || exit 0
label=$(printf '%s' "$tabinfo" | jq -r '.result.tab.label // empty')

case "$label" in
  "" | *[!0-9]*) ;;
  *) herdr tab rename "$tab" "$title" >/dev/null 2>&1 ;;
esac
exit 0
