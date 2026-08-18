#!/bin/sh
# herdr has no auto tab labels, so name the tab after Claude's own session name
# (which Claude already publishes as the terminal title)

[ "${HERDR_ENV:-}" = "1" ] || exit 0
[ -n "${HERDR_PANE_ID:-}" ] || exit 0

pane=$(herdr pane get "$HERDR_PANE_ID" 2>/dev/null) || exit 0
# herdr only strips the ✳ prefix, so the ◐/◑ spinner glyphs still come through
title=$(printf '%s' "$pane" | jq -r '(.result.pane.terminal_title_stripped // empty) | sub("^[^[:alnum:]]+"; "")')
tab=$(printf '%s' "$pane" | jq -r '.result.pane.tab_id // empty')

[ -n "$title" ] && [ -n "$tab" ] && herdr tab rename "$tab" "$title" >/dev/null 2>&1
exit 0
