#!/usr/bin/env bash
# PreToolUse hook for Bash
#
# Denies backgrounding a bare && / || chain: in `A && B &` bash backgrounds
# the WHOLE list, so a tool wrapper returns before the launch runs and the
# pending chain dies with the shell (observed: nohup log never created).
# Two correct spellings: launch as its own statement (`nohup ... &` alone),
# or group explicitly (`(cd x && nohup ... > log 2>&1) & echo PID=$!`).
#
# Self-check: bash bg-chain-guard.sh --test

set -euo pipefail

REASON='Blocked: `A && B &` backgrounds the WHOLE && chain - the tool returns before the launch runs and the chain dies with the shell. Put the launch on its own statement ending in `&` (e.g. `nohup env ... > log 2>&1 &` then `echo PID=$!`), or group it explicitly: `(cd dir && nohup ... > log 2>&1) & echo PID=$!`.'

decide() {
  local cmd
  cmd=$(jq -r '.tool_input.command // ""')
  [[ -n "$cmd" ]] || return 0
  REASON="$REASON" CMD="$cmd" python3 - "$REASON" <<'PY'
import json, sys, os

reason = sys.argv[1]
cmd = os.environ.get("CMD", "")
if not cmd:
    sys.exit(0)

n = len(cmd)

def scan(lo, hi):
    """Top-level (depth-0, quote-aware) tokens in cmd[lo:hi]."""
    i, depth = lo, 0
    while i < hi:
        c = cmd[i]
        if c == "\\":
            i += 2
            continue
        if c in "'\"":
            q, i = c, i + 1
            while i < hi and cmd[i] != q:
                i += 2 if cmd[i] == "\\" else 1
            i += 1
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth = max(0, depth - 1)
        elif depth == 0:
            two = cmd[i:i + 2]
            if two in ("&&", "||"):
                yield two, i
                i += 2
                continue
            if c == "&":
                # &>file, >&2, 2>&1 : redirects, not the async operator
                if cmd[i + 1:i + 2] == ">" or (i > 0 and cmd[i - 1] == ">"):
                    i += 1
                    continue
                yield "&", i
            elif c == "|":
                yield "|", i
            elif c == ";" or c == "\n":
                yield ";", i
        i += 1

toks = list(scan(0, n))
seg_start = 0
bad = None
for idx, (tok, pos) in enumerate(toks):
    if tok != "&":
        continue
    seg = [t for t in toks if seg_start <= t[1] < pos]
    if any(t in ("&&", "||") for t, _ in seg):
        bad = cmd[seg_start:pos].strip()
        break
    seg_start = pos + 1

if bad:
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": f"{reason} Offending async list: `{bad[:160]}`"}}))
PY
}

if [[ "${1:-}" == "--test" ]]; then
  fail=0
  check() { # name, command, expect-deny(0/1)
    out=$(jq -n --arg c "$2" '{tool_input: {command: $c}}' | decide)
    got=$([[ "$out" == *'"deny"'* ]] && echo 1 || echo 0)
    if [[ "$got" == "$3" ]]; then echo "  ok   $1"; else echo "  FAIL $1 (expected deny=$3, got $got)"; fail=1; fi
  }
  check "chain + trailing amp"      'cd /x && .venv/bin/python -m py_compile x.py && echo OK && cd helldivers2 && nohup env A=1 python srv.py > log 2>&1 &'  1
  check "chain + amp + echo"        'cd /x && nohup env A=1 python srv.py > log 2>&1 & echo "PID=$!"'                                                        1
  check "this sessions failure"     'cd /home/seroperson/hunt-re && .venv/bin/python -m py_compile x.py && echo OK && cd helldivers2 && nohup env A=1 /bin/true > /tmp/l 2>&1 & echo launched' 1
  check "or chain + amp"            'make || nohup server > log 2>&1 &'                                                                                       1
  check "standalone launch"         'nohup env A=1 python srv.py > log 2>&1 &'                                                                                0
  check "launch then echo"          'nohup env A=1 python srv.py > log 2>&1 & echo PID=$!'                                                                    0
  check "explicit group"            '(cd /x && nohup env A=1 python srv.py > log 2>&1) & echo PID=$!'                                                         0
  check "two async jobs"            'job1 & job2 & wait'                                                                                                      0
  check "pipeline backgrounded"     'cmd 2>&1 | tee log &'                                                                                                    0
  check "amp redirect"              'cmd &>log &'                                                                                                             0
  check "quoted ampersand chain"    'grep "a && b" file &'                                                                                                    0
  check "semicolon then launch"     'cd /x; nohup env A=1 python srv.py > log 2>&1 &'                                                                         0
  check "grouped and standalone"    '(make && make install) & nohup env A=1 python srv.py > log 2>&1 &'                                                       0
  check "unrelated"                 'just test'                                                                                                               0
  exit $fail
fi

decide
