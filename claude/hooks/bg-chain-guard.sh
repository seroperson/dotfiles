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
  # with &&, >&, &> and |& gone, no & left means nothing is backgrounded and the scan below cannot deny
  local rest=${cmd//&&/}
  rest=${rest//>&/}
  rest=${rest//&>/}
  rest=${rest//|&/}
  [[ $rest == *'&'* ]] || return 0
  REASON="$REASON" CMD="$cmd" python3 - "$REASON" <<'PY'
import json, re, sys, os

reason = sys.argv[1]
cmd = os.environ.get("CMD", "")
if not cmd:
    sys.exit(0)

n = len(cmd)
# a bare delimiter has to start like a word, so `$(( x << 2 ))` is not read as a heredoc
HEREDOC = re.compile(r"<<(-?)[ \t]*(?:'([^']*)'|\"([^\"]*)\"|\\?([A-Za-z_][^\s;&|<>()]*))")

def past_heredocs(i, pending):
    """Index just past the bodies of the heredocs opened on the line before i."""
    for delim, strip_tabs in pending:
        while i < n:
            end = cmd.find("\n", i)
            end = n if end < 0 else end
            line, i = cmd[i:end], end + 1
            if (line.lstrip("\t") if strip_tabs else line) == delim:
                break
    pending.clear()
    return i

def scan():
    """Top-level control operators, skipping quotes, comments and heredoc bodies."""
    i, depth, pending = 0, 0, []
    while i < n:
        c = cmd[i]
        if c == "\\":
            i += 2
            continue
        if c == "'":
            # a backslash escapes nothing inside single quotes
            close = cmd.find("'", i + 1)
            i = n if close < 0 else close + 1
            continue
        if c in "\"`":
            i += 1
            while i < n and cmd[i] != c:
                i += 2 if cmd[i] == "\\" else 1
            i += 1
            continue
        if c == "#" and (i == 0 or cmd[i - 1] in " \t\n;&|()"):
            close = cmd.find("\n", i)
            i = n if close < 0 else close
            continue
        if c == "\n":
            after = past_heredocs(i + 1, pending)
            if depth == 0:
                yield ";", after - 1
            i = after
            continue
        if cmd.startswith("<<<", i):
            i += 3
            continue
        m = HEREDOC.match(cmd, i)
        if m:
            delim = next(g for g in m.groups()[1:] if g is not None)
            pending.append((delim, m.group(1) == "-"))
            i = m.end()
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth = max(0, depth - 1)
        elif depth == 0:
            two = cmd[i:i + 2]
            if two in ("&&", "||", "|&"):
                yield two.replace("|&", "|"), i
                i += 2
                continue
            if c == "&":
                # &>file, >&2, 2>&1, <&3 : redirects, not the async operator
                if cmd[i + 1:i + 2] == ">" or (i > 0 and cmd[i - 1] in "<>"):
                    i += 1
                    continue
                yield "&", i
            elif c == "|":
                yield "|", i
            elif c == ";":
                yield ";", i
        i += 1

chained, start, bad = False, 0, None
for tok, pos in scan():
    if tok in ("&&", "||"):
        chained = True
    elif tok == "&" and chained:
        bad = cmd[start:pos].strip()
        break
    elif tok in ("&", ";"):
        chained, start = False, pos + 1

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
  check "chain in heredoc body"     $'git commit -F - <<\'EOF\'\nIn `A && B &` bash backgrounds the list\nEOF\ngit log -1'                                      0
  check "tab-stripped heredoc"      $'cat <<-EOF\n\tmake && serve &\n\tEOF\nls'                                                                                0
  check "chain after heredoc"       $'cat <<EOF\nbody\nEOF\nmake && nohup srv > log 2>&1 &'                                                                    1
  check "chain on heredoc line"     $'cat <<EOF && nohup srv > log 2>&1 &\nbody\nEOF'                                                                          1
  check "chain in comment"          'ls # a && b &'                                                                                                           0
  check "pipe stderr"               'make && cmd |& tee log'                                                                                                  0
  check "semicolon ends chain"      'make && make install; nohup srv > log 2>&1 &'                                                                            0
  check "newline ends chain"        $'make && make install\nnohup srv > log 2>&1 &'                                                                           0
  check "backslash in squotes"      "echo 'a\\' && nohup srv > log 2>&1 &"                                                                                    1
  check "arithmetic shift"          'echo $(( 1 << 2 )) && nohup srv > log 2>&1 &'                                                                            1
  exit $fail
fi

input=$(cat)
[[ $input == *'&'* || $input == *'\u0026'* ]] || exit 0
decide <<<"$input"
