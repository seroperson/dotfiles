#!/bin/sh
hooks=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd) || exit 0
fds=""
for comm in /proc/[0-9]*/comm; do
  { IFS= read -r name <"$comm"; } 2>/dev/null && [ "$name" = codex ] && fds="$fds ${comm%/comm}/fd"
done
[ -n "$fds" ] || exit 0
# the scan only learns something when a codex starts, exits or opens another rollout; the minute re-asserts a mapping herdr dropped
sig="$(($(date +%s) / 60))$fds$(find $fds -lname '*rollout-*' -printf ' %l' 2>/dev/null)"
stamp="${XDG_RUNTIME_DIR:-/tmp}/herdr-resume-watcher.sig"
prev=""
[ -r "$stamp" ] && IFS= read -r prev <"$stamp"
[ "$sig" = "$prev" ] && exit 0
printf '%s\n' "$sig" >"$stamp"
python3 "$hooks/herdr-codex.py" scan
