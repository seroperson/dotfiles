#!/usr/bin/env bash
# PreToolUse hook for Bash
#
# Denies `sleep` in any command position, including behind a wrapper word such as
# `command`, `env`, `nice`, `timeout` or `xargs`. A sleeping shell holds the turn open
# with nothing running, and the agent has two real ways to wait: a
# run_in_background command plus its task notification, or TaskOutput with
# block: true. Mirrors the sleep rule in CLAUDE.md.
#
# Self-check: bash no-sleep.sh --test

set -euo pipefail

# a quote counts as a separator, otherwise `bash -c "sleep 5; ..."` slips past
SEP=$'[;&|(){}`\'"\n]'
KEYWORD='\bdo\b|\bthen\b|\belse\b'
SLEEP_BARE="([^[:space:];&|]*/)?sleep([[:space:]]|\$)"
SLEEP_RE="(^|$SEP|$KEYWORD)[[:space:]]*$SLEEP_BARE"

# the wrapped token may also end at the shell syntax that closes it
SLEEP="([^[:space:];&|]*/)?sleep([[:space:];&|\")']|\$)"
# a wrapper word puts sleep in the command position behind its own options
WRAPPER='(command|builtin|exec|env|nohup|nice|time|timeout|xargs|stdbuf|setsid|ionice|chrt|unbuffer)'
WRAPPER_OPT='(-[[:alnum:]=/._,:-]+|[0-9]+|[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*)'
PREFIX="($WRAPPER([[:space:]]+$WRAPPER_OPT)*[[:space:]]+)+"
CMDSEP=$'[;&|(){}`\n]'
PREFIXED_RE="(^|$CMDSEP|$KEYWORD)[[:space:]]*$PREFIX$SLEEP"
# a quoted wrapped sleep with an argument is a command, without one it is a pattern
SLEEP_ARG='([^[:space:];&|]*/)?sleep[[:space:]]'
QUOTED_RE="[\"'][[:space:]]*$PREFIX$SLEEP_ARG[[:space:]]*[^\"'[:space:]]"

REASON='Blocked: `sleep` holds the turn open with nothing running. To wait on a command, pass run_in_background and act on its task notification, or use TaskOutput with block: true. To wait on a port, `curl --retry-connrefused --retry 10` retries for you.'

decide() {
  local cmd
  cmd=$(jq -r '.tool_input.command // ""')
  [[ $cmd =~ $SLEEP_RE ]] || [[ $cmd =~ $PREFIXED_RE ]] || [[ $cmd =~ $QUOTED_RE ]] || return 0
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
  check "wrapper command"   'command sleep 10'                                 1
  check "wrapper builtin"   'builtin sleep 1'                                  1
  check "wrapper exec"      'exec sleep 5'                                     1
  check "wrapper env"       'env sleep 3'                                      1
  check "env assignment"    'env FOO=1 sleep 3'                                1
  check "wrapper nohup"     'nohup sleep 9 &'                                  1
  check "wrapper nice"      'nice -n 5 sleep 2'                                1
  check "wrapper time"      'time sleep 1'                                     1
  check "wrapper timeout"   'timeout 60 sleep 30'                              1
  check "xargs on a pipe"   'printf x | xargs sleep'                           1
  check "wrapped in bash -c" 'bash -c "command sleep 10"'                      1
  check "wrapped in a loop" 'for i in 1 2; do env A=1 sleep 2; done'            1
  check "wrapped loop body" $'for i in 1 2\ndo\n  nice -n 5 sleep 2\ndone'     1
  check "wrapped single quotes" "bash -c 'command sleep 5'"                     1
  check "timeout tail pid"  'timeout 575 tail --pid=1 -f /dev/null'             0
  check "wrapper as pattern" "rg 'command sleep' ."                             0
  check "quoted bare pattern" 'rg "sleep" .'                                    0
  check "quoted wrapped pattern" 'rg "command sleep" .'                        0
  check "quoted other wrapped" 'grep -n "time sleep" notes.md'                  0
  check "quoted bare echo"  'echo "sleep"'                                      0
  check "sleep in echo text" 'echo "no sleep here"'                             0
  check "env without sleep" 'env FOO=1 just test'                              0
  out=$(jq -n '{tool_input: {}}' | decide)
  if [[ -z "$out" ]]; then echo "  ok   missing command allowed"
  else echo "  FAIL missing command (expected no output, got $out)"; fail=1; fi
  exit $fail
fi

input=$(cat)
# a command that never spells sleep cannot match, so it skips the jq parse
[[ $input == *sleep* ]] || exit 0
decide <<<"$input"
