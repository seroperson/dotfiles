#!/usr/bin/env bash
# PreToolUse hook for Bash
#
# Denies `sleep` in any command position. A sleeping shell holds the turn open
# with nothing running, and the agent has two real ways to wait: a
# run_in_background command plus its task notification, or TaskOutput with
# block: true. Mirrors the sleep rule in CLAUDE.md.
#
# Self-check: bash no-sleep.sh --test

set -euo pipefail

# a quote counts as a separator, otherwise `bash -c "sleep 5; ..."` slips past
SEP=$'[;&|(){}`\'"\n]'
KEYWORD='\bdo\b|\bthen\b|\belse\b'
SLEEP_RE="(^|$SEP|$KEYWORD)[[:space:]]*([^[:space:];&|]*/)?sleep([[:space:]]|\$)"

REASON='Blocked: `sleep` holds the turn open with nothing running. To wait on a command, pass run_in_background and act on its task notification, or use TaskOutput with block: true. To wait on a port, `curl --retry-connrefused --retry 10` retries for you.'

decide() {
  local cmd
  cmd=$(jq -r '.tool_input.command // ""')
  [[ $cmd =~ $SLEEP_RE ]] || return 0
  jq -n --arg reason "$REASON" '{hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $reason}}'
}

if [[ "${1:-}" == "--test" ]]; then
  fail=0
  check() { # name, command, expect-deny(0/1)
    out=$(jq -n --arg c "$2" '{tool_input: {command: $c}}' | decide)
    got=$([[ "$out" == *'"deny"'* ]] && echo 1 || echo 0)
    if [[ "$got" == "$3" ]]; then echo "  ok   $1"; else echo "  FAIL $1 (expected deny=$3, got $got)"; fail=1; fi
  }
  check "bare sleep"        'sleep 60'                                          1
  check "sleep then cmd"    'sleep 5; curl localhost:3000'                      1
  check "sleep and cmd"     'sleep 30 && just test'                             1
  check "cmd then sleep"    'just build; sleep 10'                              1
  check "sleep in loop"     'until curl -sf localhost:3000; do sleep 1; done'   1
  check "backgrounded"      'npm start & sleep 3'                               1
  check "absolute path"     '/bin/sleep 5'                                      1
  check "nested in quotes"  'bash -c "sleep 5; curl localhost:3000"'            1
  check "multiline"         $'cd /tmp\nsleep 5\necho done'                      1
  check "curl retry"        'curl --retry-connrefused --retry 10 localhost'     0
  check "multiline clean"   $'cd /tmp\njust build\necho done'                   0
  check "sleep as pattern"  'rg sleep .'                                        0
  check "sleep in filename" 'cat sleep.txt'                                     0
  check "unrelated"         'just test'                                         0
  out=$(jq -n '{tool_input: {}}' | decide)
  if [[ -z "$out" ]]; then echo "  ok   missing command allowed"
  else echo "  FAIL missing command (expected no output, got $out)"; fail=1; fi
  exit $fail
fi

input=$(cat)
# a command that never spells sleep cannot match, so it skips the jq parse
[[ $input == *sleep* ]] || exit 0
decide <<<"$input"
