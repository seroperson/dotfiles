#!/bin/sh
# Publish the z.ai coding-plan windows to omp and pi panes as the sidebar's
# $zai_limit token, the way zcode/hooks/herdr.sh fills $zcode_limit
#
# usagebar has no zai subscription route (its internal/limitscore/route.go
# only knows opencode-go, xai-oauth and oauth-gated anthropic/openai), so omp
# and pi panes on a z.ai backend fall through to its pay-as-you-go display -
# session spend instead of plan quota. OMP already records the server-reported
# windows in ~/.omp/agent/agent.db usage_history, so this reads those instead
# of asking the API again. Wired into the sysstats tick (herdr/sysstats.sh)
#
# Self-check: sh zai-quota.sh --test
set -u

read_value() {
	python3 - <<'PY'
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
        "select limit_id, used_fraction from usage_history"
        " where lower(trim(provider)) = 'zai' order by recorded_at asc"
    ).fetchall()
    con.close()
except sqlite3.Error:
    raise SystemExit(0)
newest = {}
for limit_id, fraction in rows:
    newest[limit_id.strip().lower()] = fraction
labels = [("zai:credits:5h", "5h"), ("zai:credits:1w", "7d")]
parts = []
for key, label in labels:
    if newest.get(key) is None:
        continue
    # an exhausted window can report above 1; clamp like usagebar does
    parts.append(f"{label}: {min(round(newest[key] * 100), 100)}%")
print(" · ".join(parts))
PY
}

if [ "${1:-}" = "--test" ]; then
	fail=0
	dir=$(mktemp -d)
	trap 'rm -rf "$dir"' EXIT HUP INT TERM
	mkdir -p "$dir/.omp/agent"
	python3 - "$dir/.omp/agent/agent.db" <<'PY'
import sqlite3
import sys
import time

con = sqlite3.connect(sys.argv[1])
con.execute(
    "create table usage_history (provider text, limit_id text,"
    " used_fraction real, recorded_at int)"
)
now = int(time.time() * 1000)
con.executemany(
    "insert into usage_history values (?,?,?,?)",
    [
        ("zai", "zai:credits:5h", 0.1165, now - 60000),
        ("zai", "zai:credits:1w", 1.5, now - 60000),
        ("zai", "zai:credits:5h", 0.25, now),
        ("anthropic", "anthropic:5h", 0.5, now),
    ],
)
con.commit()
PY
	got=$(HOME="$dir" read_value)
	if [ "$got" = "5h: 25% · 7d: 100%" ]; then
		echo "  ok   formats newest windows, clamps exhausted, ignores other providers"
	else
		echo "  FAIL formatter (expected '5h: 25% · 7d: 100%', got '$got')"
		fail=1
	fi
	# no agent.db at all must stay quiet and empty
	got=$(HOME="$dir/nohome" read_value 2>/dev/null)
	if [ -z "$got" ]; then
		echo "  ok   missing db stays quiet"
	else
		echo "  FAIL missing db produced '$got'"
		fail=1
	fi
	exit $fail
fi

bin="${HERDR_BIN_PATH:-herdr}"
runtime="${XDG_RUNTIME_DIR:-/tmp}"
cache="$runtime/herdr-zai-quota.txt"

# the db only moves when omp refreshes its windows, so a minute is plenty
now=$(date +%s)
mtime=$(stat -c %Y "$cache" 2>/dev/null || echo 0)
if [ "$now" - "$mtime" -ge 60 ]; then
	value=$(read_value)
	if [ -n "$value" ]; then
		printf '%s' "$value" >"$cache" 2>/dev/null || exit 0
	fi
fi
[ -r "$cache" ] || exit 0
value=$(cat "$cache")

# report only on change: the tick runs every few seconds, the windows do not
last=""
[ -r "$cache.last" ] && last=$(cat "$cache.last")
[ "$value" = "$last" ] && exit 0

"$bin" pane list 2>/dev/null |
	jq -r '.result.panes[] | select(.agent == "omp" or .agent == "pi") | "\(.pane_id) \(.agent)"' |
	while IFS=' ' read -r pane agent; do
		[ -n "$pane" ] || continue
		"$bin" pane report-metadata "$pane" --source zai-quota --agent "$agent" \
			--token "zai_limit=$value" --seq "$(date +%s%N)" >/dev/null 2>&1 || true
	done
printf '%s' "$value" >"$cache.last" 2>/dev/null || true
