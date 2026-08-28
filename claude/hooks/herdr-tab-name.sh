#!/bin/sh
# Name the herdr tab AND pane after Claude's own session name
# (which Claude already publishes as the terminal title)
#
# One agent per tab claims the tab itself; with several agents sharing a tab
# the first one takes the tab label and the rest name only their own pane,
# so every row in the agents sidebar stays distinct (usagebar composes
# "Tab・Pane" from both labels)

[ "${HERDR_ENV:-}" = "1" ] || exit 0
[ -n "${HERDR_PANE_ID:-}" ] || exit 0

pane=$(herdr pane get "$HERDR_PANE_ID" 2>/dev/null) || exit 0
if [ -n "${1:-}" ]; then
  # explicit title, for agents that publish no terminal title of their own
  # (zcode/hooks/herdr.sh derives one from the session's first prompt)
  title=$1
else
  # herdr only strips the ✳ prefix, so the ◐/◑ spinner glyphs still come through
  title=$(printf '%s' "$pane" | jq -r '(.result.pane.terminal_title_stripped // empty) | sub("^[^[:alnum:]]+"; "")')
fi
tab=$(printf '%s' "$pane" | jq -r '.result.pane.tab_id // empty')

[ -n "$title" ] && [ -n "$tab" ] || exit 0
# a fresh tab's default label is its ordinal in the workspace ("3"), not its
# public number, so "label == number" misses - any purely numeric label is a
# default one and therefore unclaimed
tabinfo=$(herdr tab get "$tab" 2>/dev/null) || exit 0
label=$(printf '%s' "$tabinfo" | jq -r '.result.tab.label // empty')

case "$label" in
  "" | *[!0-9]*) herdr pane rename "$HERDR_PANE_ID" "$title" >/dev/null 2>&1 ;;
  *) herdr tab rename "$tab" "$title" >/dev/null 2>&1 ;;
esac
exit 0
