#!/bin/sh
set -u

event=$1
seconds=$2
hook=$3
shift 3
target="${0%/*}/$hook"
started=$(date +%s)
case "$hook" in
  *.py) set -- python3 "$target" "$@" ;;
  *) set -- "$target" "$@" ;;
esac

output=$(timeout -k 1 "$seconds" "$@")
status=$?
if [ "$status" -eq 0 ]; then
  [ -z "$output" ] || printf '%s\n' "$output"
  exit 0
fi

case "$status" in
  124) failure="timed out after ${seconds}s" ;;
  *) failure="exited with status $status" ;;
esac
failure="$failure, $(( $(date +%s) - started ))s elapsed at $(date -u +%FT%TZ)"
case "$hook" in
  rtk-rewrite.sh|atuin-hook.sh|herdr-codex.py)
    printf '{"systemMessage":"%s %s %s"}\n' "$event" "$hook" "$failure"
    ;;
  *)
    if [ "$status" -eq 2 ]; then
      [ -z "$output" ] || printf '%s\n' "$output"
    else
      printf '%s %s %s\n' "$event" "$hook" "$failure" >&2
    fi
    exit 2
    ;;
esac
