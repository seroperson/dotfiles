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

[ -n "${HERDR_SOCKET_PATH:-}" ] || exit 0

# --all (prefix+u in herdr/config.toml) re-labels every agent pane, e.g. after a /rename no hook announces
# --auto (the herdr/sysstats.sh tab-bar tick) is the same sweep, skipping panes
# whose label already matches, so a /rename lands within one tick
if [ "${1:-}" = "--all" ] || [ "${1:-}" = "--auto" ]; then
  herdr pane list 2>/dev/null |
    jq -r '.result.panes[] | select(.agent) | @base64' | {
      while IFS= read -r encoded; do
        (
          pane=$(printf '%s' "$encoded" | base64 -d) || exit 0
          id=$(printf '%s' "$pane" | jq -r '.pane_id')
          agent=$(printf '%s' "$pane" | jq -r '.agent')
          cwd=$(printf '%s' "$pane" | jq -r '.foreground_cwd // ""')
          session=$(printf '%s' "$pane" | jq -r '.agent_session.value // ""')
          title=$(printf '%s' "$pane" | jq -r '.title // ""')
          fallback=""
          case $agent in
            claude)
              transcript=""
              case $session in
                "" | *[!a-zA-Z0-9-]*) ;;
                *) transcript=$(find "$HOME/.claude/projects" -maxdepth 2 -name "$session.jsonl" 2>/dev/null | head -n 1) ;;
              esac
              ;;
            # herdr tracks a pi or omp session by its file, which records /name and /rename too
            pi | omp) transcript=$session ;;
            # codex records /rename in its sqlite thread store, not the rollout
            codex) transcript="" ;;
            # OpenCode keeps sessions in sqlite too, but its terminal title carries the session name
            opencode) transcript="" ;;
            *) transcript=""; fallback=$title; [ -n "$fallback" ] || exit 0 ;;
          esac
          jq -nc --arg cwd "$cwd" --arg transcript "$transcript" --arg sid "$session" --arg agent "$agent" \
            '{cwd: $cwd, transcript_path: $transcript, session_id: $sid, expected_agent: $agent}' |
            HERDR_ENV=1 HERDR_PANE_ID=$id sh "$0" ${fallback:+"$fallback"}
        )
      done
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
[ -n "$agent" ] || exit 0
expected_agent=$(printf '%s' "$payload" | jq -r '.expected_agent // empty' 2>/dev/null)
[ -z "$expected_agent" ] || [ "$agent" = "$expected_agent" ] || exit 0

cwd=$(printf '%s' "$payload" | jq -r '.cwd // empty' 2>/dev/null)
[ -n "$cwd" ] || cwd=$(printf '%s' "$pane" | jq -r '.result.pane.foreground_cwd // empty')
transcript=$(printf '%s' "$payload" | jq -r '.transcript_path // empty' 2>/dev/null)
current=$(printf '%s' "$pane" | jq -r '.result.pane.title // empty')
session_id=$(printf '%s' "$payload" | jq -r '.session_id // empty' 2>/dev/null)
mapped=$(printf '%s' "$pane" | jq -r '.result.pane.agent_session.value // empty')
[ -z "$session_id" ] || [ "$session_id" = "$mapped" ] || exit 0
# the sidebar's $context token is usagebar's (its codex provider reads the
# rollouts itself); publishing here too made the row blink between two windows

worktree() {
  git -C "$1" rev-parse --path-format=absolute --git-dir --git-common-dir --show-toplevel 2>/dev/null | {
    read -r dir; read -r common; read -r top
    [ -n "$top" ] && [ "$dir" != "$common" ] && basename "$top"
  }
}

title=""
# an explicit codex /rename beats the worktree label; unnamed sessions keep it
if [ "$agent" = codex ]; then
  [ -n "$mapped" ] || exit 0
  title=$(python3 "$(dirname "$0")/herdr-codex.py" name "$mapped" "$HERDR_PANE_ID" 2>/dev/null) || exit 0
fi
[ -n "$cwd" ] && [ -z "$title" ] && title=$(worktree "$cwd")
if [ -z "$title" ] && [ -f "$transcript" ]; then
  # Claude's /rename lands as custom-title, pi's /name as session_info, omp's /rename as title_change
  title=$(grep -aE '"type"[[:space:]]*:[[:space:]]*"(custom-title|session_info|title_change)"' "$transcript" 2>/dev/null | jq -Rr 'fromjson? | select(.type == "custom-title" or .type == "session_info" or .type == "title_change") | (.customTitle // .name // .title // "") | @base64' | tail -n 1 | base64 -d)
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
  # OpenCode titles its terminal "OC | <session title>", and plain "OpenCode" until the session has one
  if [ "$agent" = opencode ]; then
    case $title in
      "OC | "*) title=${title#"OC | "} ;;
      OpenCode) title="" ;;
    esac
  fi
fi
[ -n "$title" ] || exit 0

# scoped to the agent, so herdr drops it on exit instead of leaving it on the shell's pane border
if [ "$title" != "$current" ]; then
  herdr pane report-metadata "$HERDR_PANE_ID" --source herdr-tab-name --agent "$agent" --title "$title" >/dev/null 2>&1
fi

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
