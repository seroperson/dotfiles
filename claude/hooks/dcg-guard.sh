#!/usr/bin/env bash
# Claude Code treats a hook timeout, a missing binary, a crash and malformed
# JSON as non-blocking, and dcg's own default for unparseable input is allow -
# so every uncertain branch here becomes an explicit exit 2, the one signal
# that blocks unconditionally.
# `dcg hook` rather than bare `dcg`: the latter rewrites settings.json to a raw
# store path on every run, which a later nix GC turns into a broken hook
# --batch: plain hook mode signals allow by printing nothing, which a crash also does

set -uo pipefail

PATH="$HOME/.nix-profile/bin:$HOME/.local/bin:$PATH"

GUARD_TIMEOUT=5

deny() {
  printf 'dcg-guard: %s\n' "$1" >&2
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"dcg-guard: %s"}}\n' "$1"
  exit 2
}

input=$(cat) || deny "could not read hook input"
[ -n "$input" ] || deny "empty hook input"

command -v dcg >/dev/null 2>&1 || deny "dcg not on PATH"
command -v jq >/dev/null 2>&1 || deny "jq not on PATH, cannot validate verdict"
command -v timeout >/dev/null 2>&1 || deny "timeout not on PATH"
command -v python3 >/dev/null 2>&1 || deny "python3 not on PATH"

directory_verdict=$(printf '%s' "$input" | bash "$(dirname "${BASH_SOURCE[0]}")/no-cd-prefix.sh" "${1:-}") || deny "working-directory guard failed"
if [ -n "$directory_verdict" ]; then
  printf '%s\n' "$directory_verdict"
  printf '%s\n' "$directory_verdict" | jq -r '.hookSpecificOutput.permissionDecisionReason' >&2
  exit 2
fi

# the python pass only unwraps rtk prefixes, so input that never mentions rtk is validated by one jq instead
expected=""
case $input in
  *rtk*) ;;
  *)
    input=$(printf '%s' "$input" | jq -cse 'if length == 1 and (.[0].tool_input.command | type) == "string" and (.[0].tool_input.command | test("\\S")) then .[0] else error("missing command") end' 2>/dev/null) || deny "could not normalize hook input"
    expected=1
    ;;
esac
[ -n "${expected:-}" ] || input=$(printf '%s' "$input" | python3 -c '
import json, re, sys

event = json.load(sys.stdin)
command = event["tool_input"]["command"]
if not isinstance(command, str) or not command.strip():
    raise ValueError("missing command")
print(json.dumps(event))

prefix = re.compile(
    r"""(?P<lead>(?:^|[;&|()\n])[ \t]*(?:(?:env|command|exec|nohup|[A-Za-z_][A-Za-z_0-9]*=[^\s;&|()]+)[ \t]+)*"""
    r"""|\b(?:sh|bash|zsh|dash|ksh)[ \t]+-c[ \t]+["\x27])"""
    r"""(?:"[^"\n]*/rtk"|\x27[^\x27\n]*/rtk\x27|(?:[^\s"\x27`;&|()]+/)?rtk)"""
    r"""(?:[ \t]+(?:-v+|--verbose|--skip-env))*[ \t]+"""
    r"""(?:(?P<mode>proxy|bypass|run|summary|err|test)[ \t]+)?(?:--skip-env[ \t]+)*"""
    r"""(?:--shell(?:=|[ \t]+)(?P<shell>[^\s;&|()]+)[ \t]+)?"""
    r"""(?P<string>-c[ \t]+|--command(?:=|[ \t]+))?"""
)

def unwrap(match):
    mode = match["mode"]
    if mode == "run" and match["string"]:
        return match["lead"] + (match["shell"] or "sh") + " -c "
    if mode in ("summary", "err", "test") and match["shell"]:
        return match["lead"] + match["shell"] + " -c "
    return match["lead"]

unwrapped = command
while True:
    candidate = prefix.sub(unwrap, unwrapped)
    if candidate == unwrapped:
        break
    unwrapped = candidate
if unwrapped != command:
    event["tool_input"]["command"] = unwrapped
    print(json.dumps(event))
') || deny "could not normalize hook input"
[ -n "${expected:-}" ] || expected=$(printf '%s\n' "$input" | jq -s length) || deny "could not validate hook input"

verdict=$(timeout -k 1 "$GUARD_TIMEOUT" dcg hook --batch <<<"$input" 2>/dev/null)
status=$?
[ "$status" -eq 124 ] && deny "dcg timed out after ${GUARD_TIMEOUT}s"

decision=$(printf '%s' "$verdict" | jq -sr --argjson expected "$expected" '
  if length != $expected then empty
  elif any(.[]; .decision == "deny") then "deny"
  elif any(.[]; .decision == "indeterminate") then "indeterminate"
  elif all(.[]; .decision == "allow") then "allow"
  else empty end' 2>/dev/null)
verdicts() {
  local summary
  summary=$(printf '%s' "$verdict" | jq -sr 'if length == 0 then "none" else map(.decision // "none") | sort | group_by(.) | map("\(.[0])x\(length)") | join(",") end' 2>/dev/null) || summary=unparsable
  printf '%s' "${summary:-unparsable}"
}
[ "$decision" != indeterminate ] || deny "dcg could not complete safety analysis (status $status, verdicts: $(verdicts))"
[ "$status" -eq 0 ] || [ "$decision" = deny ] || deny "dcg exited with status $status without a blocking verdict (verdicts: $(verdicts))"

case "$decision" in
  allow) exit 0 ;;
  deny)
    rule=$(printf '%s' "$verdict" | jq -sr 'map(select(.decision == "deny"))[0].rule_id // "unknown rule"' 2>/dev/null)
    deny "blocked by $rule - run 'dcg explain' for detail"
    ;;
  *) deny "dcg returned no usable decision (status $status, verdicts: $(verdicts))" ;;
esac
