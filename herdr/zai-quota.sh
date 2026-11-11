#!/bin/sh
# Publish the z.ai coding-plan windows to omp, pi and opencode panes as the sidebar's
# $zai_limit token, the way zcode/hooks/herdr.sh fills $zcode_limit
#
# usagebar has no zai subscription route (its internal/limitscore/route.go
# only knows opencode-go, xai-oauth and oauth-gated anthropic/openai), so omp
# and pi panes on a z.ai backend fall through to its pay-as-you-go display -
# session spend instead of plan quota. OMP already records the server-reported
# windows in ~/.omp/agent/agent.db usage_history, so this reads those instead
# of asking the API again, rendering them the way omp's own footer does:
# "5h 14% (59m) · 7d 37% (5d 19h)". Wired into the sysstats tick
# (herdr/sysstats.sh)
#
# Self-check: sh zai-quota.sh --test
set -u

read_windows() {
	python3 - <<'PY'
import json
import os
import sqlite3

db = os.path.join(os.path.expanduser("~"), ".omp", "agent", "agent.db")
if not os.path.exists(db):
    raise SystemExit(0)
try:
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=0.5)
except sqlite3.Error:
    raise SystemExit(0)
try:
    rows = con.execute(
        "select limit_id, used_fraction, resets_at from usage_history"
        " where lower(trim(provider)) = 'zai' order by recorded_at asc"
    ).fetchall()
    con.close()
except sqlite3.Error:
    raise SystemExit(0)
newest = {}
resets = {}
for limit_id, fraction, resets_at in rows:
    key = limit_id.strip().lower()
    newest[key] = fraction
    # a newer row with resets_at 0 means omp did not learn the reset that
    # time, not that the window stopped resetting
    if resets_at:
        resets[key] = resets_at
windows = [
    {"id": key, "fraction": newest[key], "resets_at": resets.get(key, 0)}
    for key, value in newest.items()
]
print(json.dumps(windows))
PY
}

format_windows() {
	python3 - "$1" <<'PY'
import json
import sys
import time

try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        windows = json.load(handle)
except (OSError, ValueError):
    raise SystemExit(0)
now_ms = time.time() * 1000
labels = [("zai:credits:5h", "5h"), ("zai:credits:1w", "7d")]


def remaining(resets_at):
    """omp footer style: minutes under an hour, hours+minutes under a day,
    days+hours beyond that; an expired or absent reset shows no countdown"""
    if not resets_at:
        return None
    minutes = int((resets_at - now_ms) // 60000)
    if minutes <= 0:
        return "0m"
    days, rest = divmod(minutes, 1440)
    hours, minutes = divmod(rest, 60)
    if days:
        return f"{days}d {hours}h"
    if hours:
        return f"{hours}h {minutes}m"
    return f"{minutes}m"


by_id = {window["id"]: window for window in windows}
parts = []
for key, label in labels:
    window = by_id.get(key)
    if window is None or window.get("fraction") is None:
        continue
    # an exhausted window can report above 1; clamp like usagebar does
    percent = min(round(window["fraction"] * 100), 100)
    countdown = remaining(window.get("resets_at"))
    parts.append(f"{label} {percent}%" + (f" ({countdown})" if countdown else ""))
print(" · ".join(parts))
PY
}

if [ "${1:-}" = "--test" ]; then
	fail=0
	dir=$(mktemp -d)
	trap 'rm -rf "$dir"' EXIT HUP INT TERM
	mkdir -p "$dir/.omp/agent"
	# reset margins absorb the seconds between fixture creation and formatting
	python3 - "$dir/.omp/agent/agent.db" <<'PY'
import json
import sqlite3
import sys
import time

now_ms = time.time() * 1000
con = sqlite3.connect(sys.argv[1])
con.execute(
    "create table usage_history (provider text, limit_id text,"
    " used_fraction real, resets_at int, recorded_at int)"
)
con.executemany(
    "insert into usage_history values (?,?,?,?,?)",
    [
        ("zai", "zai:credits:5h", 0.1165, now_ms + 59 * 60000 + 30000, now_ms - 60000),
        ("zai", "zai:credits:1w", 1.5, now_ms + (5 * 1440 + 19 * 60) * 60000 + 1800000, now_ms - 60000),
        # newer observation wins for the fraction, and its reset is expired
        ("zai", "zai:credits:5h", 0.25, now_ms - 60000, now_ms),
        # newer observation that did not learn the reset falls back to the older one
        ("zai", "zai:credits:1w", 1.5, 0, now_ms),
        ("anthropic", "anthropic:5h", 0.5, now_ms, now_ms),
    ],
)
con.commit()
PY
	HOME="$dir" sh "$0" --dump-windows >"$dir/windows.json" 2>/dev/null || true
	got=$(sh "$0" --format-file "$dir/windows.json")
	if [ "$got" = "5h 25% (0m) · 7d 100% (5d 19h)" ]; then
		echo "  ok   newest windows, reset fallback, expired countdown, clamp, other providers"
	else
		echo "  FAIL formatter (expected '5h 25% (0m) · 7d 100% (5d 19h)', got '$got')"
		fail=1
	fi
	# no agent.db at all must stay quiet and empty
	HOME="$dir/nohome" sh "$0" --dump-windows >"$dir/empty.json" 2>/dev/null || true
	got=$(sh "$0" --format-file "$dir/empty.json")
	if [ -z "$got" ]; then
		echo "  ok   missing db stays quiet"
	else
		echo "  FAIL missing db produced '$got'"
		fail=1
	fi
	exit $fail
fi

# --dump-windows / --format-file are test seams, not for interactive use
if [ "${1:-}" = "--dump-windows" ]; then
	read_windows
	exit 0
fi
if [ "${1:-}" = "--format-file" ]; then
	format_windows "$2"
	exit 0
fi

bin="${HERDR_BIN_PATH:-herdr}"
runtime="${XDG_RUNTIME_DIR:-/tmp}"
cache="$runtime/herdr-zai-quota.json"

# the db only moves when omp refreshes its windows, so a minute is plenty; the
# countdown is recomputed from the cached resets_at on every tick instead
now=$(date +%s)
mtime=$(stat -c %Y "$cache" 2>/dev/null || echo 0)
if [ $((now - mtime)) -ge 60 ]; then
	windows=$(read_windows)
	if [ -n "$windows" ] && [ "$windows" != "[]" ]; then
		tmp="$cache.$$"
		printf '%s' "$windows" >"$tmp" 2>/dev/null || exit 0
		mv -f "$tmp" "$cache"
	fi
fi
[ -r "$cache" ] || exit 0
value=$(format_windows "$cache")

# report only when the rendered line changes: the tick runs every few seconds
last=""
[ -r "$cache.last" ] && last=$(cat "$cache.last")
[ "$value" = "$last" ] && exit 0

"$bin" pane list 2>/dev/null |
	jq -r '.result.panes[] | select(.agent == "omp" or .agent == "pi" or .agent == "opencode") | "\(.pane_id) \(.agent)"' |
	while IFS=' ' read -r pane agent; do
		[ -n "$pane" ] || continue
		"$bin" pane report-metadata "$pane" --source zai-quota --agent "$agent" \
			--token "zai_limit=$value" --seq "$(date +%s%N)" >/dev/null 2>&1 || true
	done
printf '%s' "$value" >"$cache.last" 2>/dev/null || true
