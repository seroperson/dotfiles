#!/usr/bin/env bash
# PreToolUse hook for mcp__claude-in-chrome__computer
#
# Blocks the two image-producing actions and lets the eleven interaction
# actions through. A screenshot costs ~15k tokens against ~800 for text, and
# it is re-read on every later turn of the session, so reading a page this way
# is the single most expensive thing the browser tools do. Mirrors the browser
# rule in CLAUDE.md.
#
# Self-check: bash no-browser-screenshot.sh --test

set -euo pipefail

REASON='Blocked: `computer` screenshot/zoom is for reading a page, which costs ~15k tokens and is re-read every later turn. Use get_page_text, read_page or find instead. Clicking, typing and scrolling via `computer` are still allowed.'

decide() {
  jq --arg reason "$REASON" '
    if (.tool_input.action // "") as $a | $a == "screenshot" or $a == "zoom"
    then {hookSpecificOutput: {
            hookEventName: "PreToolUse",
            permissionDecision: "deny",
            permissionDecisionReason: $reason}}
    else empty
    end'
}

if [[ "${1:-}" == "--test" ]]; then
  fail=0
  check() { # name, payload, expect-deny(0/1)
    out=$(printf '%s' "$2" | decide)
    got=$([[ "$out" == *'"deny"'* ]] && echo 1 || echo 0)
    if [[ "$got" == "$3" ]]; then echo "  ok   $1"; else echo "  FAIL $1 (expected deny=$3, got $got)"; fail=1; fi
  }
  check "screenshot denied"  '{"tool_input":{"action":"screenshot","tabId":1}}'        1
  check "zoom denied"        '{"tool_input":{"action":"zoom","tabId":1}}'              1
  check "left_click allowed" '{"tool_input":{"action":"left_click","tabId":1}}'        0
  check "type allowed"       '{"tool_input":{"action":"type","text":"hi","tabId":1}}'  0
  check "scroll allowed"     '{"tool_input":{"action":"scroll","tabId":1}}'            0
  check "missing action ok"  '{"tool_input":{"tabId":1}}'                              0
  exit $fail
fi

decide
