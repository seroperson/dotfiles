#!/bin/sh
# Open a new herdr tab running zcode, in the focused pane's cwd.
#
# `herdr agent start --kind` is a closed enum (pi, claude, codex, ... ) with no
# zcode entry, so the tab comes up on a plain shell and the command is typed
# into it over the socket API - pane.send_text has no CLI wrapper.
#
# Bound to prefix+z in herdr/config.toml.
#
# Self-check: sh new-zcode-tab.sh --test

set -eu

if [ "${1:-}" = "--test" ]; then
  # No herdr server here, so only the argument-free failure paths are checked:
  # the script must stay quiet and never create anything without a socket.
  fail=0
  out=$(HERDR_SOCKET_PATH= sh "$0" 2>&1) && rc=0 || rc=$?
  if [ "$rc" = 0 ] && [ -z "$out" ]; then echo "  ok   no socket is a silent no-op"
  else echo "  FAIL no socket (rc=$rc, out='$out')"; fail=1; fi
  exit $fail
fi

[ -n "${HERDR_SOCKET_PATH:-}" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

# foreground_cwd follows a `cd` inside the pane; cwd is where the shell started
cwd=$(herdr pane current 2>/dev/null |
      jq -r '(.result.pane.foreground_cwd // .result.pane.cwd) // empty') || cwd=

if [ -n "$cwd" ]; then
  tab=$(herdr tab create --cwd "$cwd" --focus 2>/dev/null) || exit 0
else
  tab=$(herdr tab create --focus 2>/dev/null) || exit 0
fi

pane=$(printf '%s' "$tab" | jq -r '.result.root_pane.pane_id // empty')
[ -n "$pane" ] || exit 0

# The pty buffers what is typed before the prompt appears, but zsh's line
# editor can swallow it if it initialises mid-write; a short settle is cheaper
# than polling for a prompt whose shape starship decides
sleep 0.5

HERDR_TARGET_PANE="$pane" python3 - <<'PY'
import json, os, socket

# \r, not \n: a terminal's Enter is ^M, and zsh/bindkey.zsh binds ^J to cd_up,
# so a newline here runs `cd ..` and pushes the typed command back onto the
# line editor unexecuted
request = {
    "id": "herdr:new-zcode-tab",
    "method": "pane.send_text",
    "params": {"pane_id": os.environ["HERDR_TARGET_PANE"], "text": "zcode\r"},
}
try:
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.settimeout(2)
    client.connect(os.environ["HERDR_SOCKET_PATH"])
    client.sendall((json.dumps(request) + "\n").encode())
    client.recv(4096)
    client.close()
except Exception:
    pass
PY
