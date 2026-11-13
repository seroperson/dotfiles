#!/bin/sh
# Label the agent's herdr sidebar row: its git worktree, else its session name, else its own title

# Self-check: sh herdr-tab-name.sh --test
if [ "${1:-}" = "--test" ]; then
  # No herdr server here, so only the argument-free failure paths are checked:
  # every mode must stay quiet and change nothing without a socket.
  fail=0
  for mode in "" "--all"; do
    out=$(HERDR_SOCKET_PATH= sh "$0" $mode </dev/null 2>&1) && rc=0 || rc=$?
    if [ "$rc" = 0 ] && [ -z "$out" ]; then echo "  ok   no socket, ${mode:-per-pane} is a silent no-op"
    else echo "  FAIL no socket, ${mode:-per-pane} (rc=$rc, out='$out')"; fail=1; fi
  done
  exit $fail
fi

[ -n "${HERDR_SOCKET_PATH:-}" ] || exit 0

# --all (prefix+u in herdr/config.toml) re-labels every agent pane, e.g. after a /rename no hook announces
if [ "${1:-}" = "--all" ]; then
  state="${XDG_RUNTIME_DIR:-/tmp}/herdr-tab-name"
  [ -d "$state" ] || mkdir -p "$state"
  us=$(printf '\037')
  herdr pane list 2>/dev/null |
    jq -r '.result.panes[] | select(.agent) | [.pane_id, .agent, .foreground_cwd // "", .agent_session.value // "", .title // ""] | map(gsub("[\n\u001f]"; " ")) | join("\u001f")' | {
      while IFS=$us read -r id agent cwd session title; do
        fallback=""
        case $agent in
          claude)
            transcript=""
            case $session in
              "" | *[!a-zA-Z0-9-]*) ;;
              *)
                [ -r "$state/$session.path" ] && IFS= read -r transcript <"$state/$session.path"
                if [ ! -f "$transcript" ]; then
                  transcript=$(find "$HOME/.claude/projects" -maxdepth 2 -name "$session.jsonl" 2>/dev/null | head -n 1)
                  printf '%s' "$transcript" >"$state/$session.path"
                fi
                ;;
            esac
            ;;
          # herdr tracks a pi or omp session by its file, which records /name and /rename too
          pi | omp) transcript=$session ;;
          # codex records /rename in its sqlite thread store, not the rollout
          codex) transcript="" ;;
          # OpenCode keeps sessions in sqlite too, but its terminal title carries the session name
          opencode) transcript="" ;;
          *) transcript=""; fallback=$title; [ -n "$fallback" ] || continue ;;
        esac
        jq -nc --arg cwd "$cwd" --arg transcript "$transcript" --arg sid "$session" --arg agent "$agent" \
          '{cwd: $cwd, transcript_path: $transcript, session_id: $sid, expected_agent: $agent}' |
          HERDR_ENV=1 HERDR_PANE_ID=$id sh "$0" ${fallback:+"$fallback"}
      done
    }
  herdr notification show "Agent labels refreshed" >/dev/null 2>&1
  exit 0
fi

[ "${HERDR_ENV:-}" = "1" ] || exit 0
[ -n "${HERDR_PANE_ID:-}" ] || exit 0

# empty for zcode and hermes, which consume their own payload before calling in
payload=$(cat)
pane=$(herdr pane get "$HERDR_PANE_ID" 2>/dev/null) || exit 0
us=$(printf '\037')
IFS=$us read -r agent pane_cwd current mapped term tab <<EOF
$(printf '%s' "$pane" | jq -r '.result.pane | [.agent, .foreground_cwd, .title, .agent_session.value, (.terminal_title_stripped // "" | sub("^[^[:alnum:]]+"; "")), .tab_id] | map(. // "" | tostring | gsub("[\n\u001f]"; " ")) | join("\u001f")' 2>/dev/null)
EOF
[ -n "$agent" ] || exit 0
IFS=$us read -r expected_agent cwd transcript session_id <<EOF
$(printf '%s' "$payload" | jq -r '[.expected_agent, .cwd, .transcript_path, .session_id] | map(. // "" | tostring | gsub("[\n\u001f]"; " ")) | join("\u001f")' 2>/dev/null)
EOF
[ -z "$expected_agent" ] || [ "$agent" = "$expected_agent" ] || exit 0

[ -n "$cwd" ] || cwd=$pane_cwd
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
  # long sessions repeat their title line thousands of times, so only bytes past the last scan are parsed; the overlap re-reads a line cut mid-write
  cache="${XDG_RUNTIME_DIR:-/tmp}/herdr-tab-name/${transcript##*/}.title"
  size=$(stat -c %s "$transcript")
  offset=0
  cached=""
  [ -r "$cache" ] && { IFS= read -r offset; IFS= read -r cached; } <"$cache"
  [ "${offset:-0}" -le "$size" ] 2>/dev/null || { offset=0; cached=""; }
  from=$((offset > 65536 ? offset - 65536 : 0))
  # Claude's /rename lands as custom-title, pi's /name as session_info, omp's /rename as title_change
  found=$(tail -c "+$((from + 1))" "$transcript" | grep -aE '"type"[[:space:]]*:[[:space:]]*"(custom-title|session_info|title_change)"' 2>/dev/null | jq -Rr 'fromjson? | select(.type == "custom-title" or .type == "session_info" or .type == "title_change") | (.customTitle // .name // .title // "") | @base64' | tail -n 1 | base64 -d)
  title=${found:-$cached}
  mkdir -p "${cache%/*}"
  printf '%s\n%s\n' "$size" "$title" >"$cache"
fi
if [ -z "$title" ] && [ -n "${1:-}" ]; then
  # explicit title, for agents that publish no terminal title of their own
  # (zcode/hooks/herdr.sh derives one from the session's first prompt)
  title=$1
elif [ -z "$title" ] && [ "$agent" != codex ]; then
  # codex is excluded: its titles churn per turn and a reused pane inherits
  # the dead session's title, so codex labels come only from worktree or sqlite
  # herdr only strips the ✳ prefix, so the ◐/◑ spinner glyphs still come through
  title=$term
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
