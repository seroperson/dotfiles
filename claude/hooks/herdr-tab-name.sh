#!/bin/sh
# Label the agent's herdr sidebar row: its git worktree, else its session name, else its own title

# --all (prefix+u in herdr/config.toml) re-labels every agent pane, e.g. after a /rename no hook announces
if [ "${1:-}" = "--all" ]; then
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
            # herdr tracks a pi session by its file, which records /name too
            pi) transcript=$session ;;
            *) transcript="" ;;
          esac
          # other agents keep their in-process label unless a worktree or session name outranks it
          [ "$agent" = claude ] || [ -n "$title" ] || exit 0
          jq -nc --arg cwd "$cwd" --arg transcript "$transcript" '{cwd: $cwd, transcript_path: $transcript}' |
            HERDR_ENV=1 HERDR_PANE_ID=$id sh "$0" ${title:+"$title"}
        ) &
      done
      wait
    }
  herdr notification show "Agent labels refreshed" >/dev/null 2>&1
  exit 0
fi

[ "${HERDR_ENV:-}" = "1" ] || exit 0
[ -n "${HERDR_PANE_ID:-}" ] || exit 0

# empty for zcode and hermes, which consume their own payload before calling in
payload=$(cat)
pane=$(herdr pane get "$HERDR_PANE_ID" 2>/dev/null) || exit 0

cwd=$(printf '%s' "$payload" | jq -r '.cwd // empty' 2>/dev/null)
[ -n "$cwd" ] || cwd=$(printf '%s' "$pane" | jq -r '.result.pane.foreground_cwd // empty')
transcript=$(printf '%s' "$payload" | jq -r '.transcript_path // empty' 2>/dev/null)

worktree() {
  git -C "$1" rev-parse --path-format=absolute --git-dir --git-common-dir --show-toplevel 2>/dev/null | {
    read -r dir; read -r common; read -r top
    [ -n "$top" ] && [ "$dir" != "$common" ] && basename "$top"
  }
}

title=""
[ -n "$cwd" ] && title=$(worktree "$cwd")
if [ -z "$title" ] && [ -f "$transcript" ]; then
  # Claude's /rename lands as custom-title, pi's /name as session_info
  title=$(grep -E '^\{"type":"(custom-title|session_info)"' "$transcript" | tail -n 1 | jq -r '.customTitle // .name // empty')
fi
if [ -z "$title" ] && [ -n "${1:-}" ]; then
  # explicit title, for agents that publish no terminal title of their own
  # (zcode/hooks/herdr.sh derives one from the session's first prompt)
  title=$1
elif [ -z "$title" ]; then
  # herdr only strips the ✳ prefix, so the ◐/◑ spinner glyphs still come through
  title=$(printf '%s' "$pane" | jq -r '(.result.pane.terminal_title_stripped // empty) | sub("^[^[:alnum:]]+"; "")')
  # Claude's title before it has named the session, which would claim the tab for good
  [ "$title" = "Claude Code" ] && title=""
fi
[ -n "$title" ] || exit 0

agent=$(printf '%s' "$pane" | jq -r '.result.pane.agent // empty')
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
