#!/usr/bin/env bash
set -euo pipefail

exec python3 -I -c '
import json, os, re, shlex, sys

try:
    event = json.load(sys.stdin)
except (ValueError, TypeError):
    sys.exit(0)
if not isinstance(event, dict) or not isinstance(event.get("tool_input"), dict):
    sys.exit(0)
inputs = event["tool_input"]
command = inputs.get("command")
if not isinstance(command, str):
    sys.exit(0)
pattern = r"""^\s*cd[ \t]+(?:--[ \t]+)?(?P<path>"[^"$`\\\n]*"|\x27[^\x27\n]*\x27|/[^\s;&|<>"\x27`$()\\]+)[ \t]*(?:&&|;|\n)(?=[ \t]*\S)"""
match = re.match(pattern, command)
if not match:
    sys.exit(0)
path = shlex.split(match["path"])[0]
if not os.path.isabs(path) or ".." in path.split("/"):
    sys.exit(0)
native = "--native-dir" in sys.argv[1:]
cwd = event.get("cwd")
override = inputs.get("workdir") or inputs.get("cwd")
if isinstance(override, str) and override:
    if os.path.isabs(override):
        cwd = override
    elif isinstance(cwd, str) and os.path.isabs(cwd):
        cwd = os.path.join(cwd, override)
    else:
        cwd = None
redundant = isinstance(cwd, str) and os.path.isabs(cwd) and os.path.normpath(path) == os.path.normpath(cwd)
if not native and not redundant:
    sys.exit(0)
reason = (
    "Blocked: use the shell tool\x27s cwd/workdir argument, or change_dir once before dependent calls, instead of a leading absolute cd prefix"
    if native else
    "Blocked: this leading absolute cd repeats the execution directory; remove the prefix and run the command directly"
)
reason += "; an intentional shell-scoped directory change can use a subshell"
print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": reason}}))
' "$@"
