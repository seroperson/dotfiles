#!/usr/bin/env python3
import json
import re
import sys

# a model passed per call outranks the agent definition's model, so only the definitions get to pick one
MODEL_OPT = re.compile(r"""([{,]\s*)model\s*:\s*(['"`])[^'"`$\n]*\2(\s*,)?""")


def respond(output: dict) -> None:
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", **output}}))


def main() -> None:
    event = json.load(sys.stdin)
    tool_input = dict(event.get("tool_input") or {})
    if event.get("tool_name") == "Agent":
        if tool_input.pop("model", None) is None:
            return
        respond({"updatedInput": tool_input})
        return
    path = tool_input.get("scriptPath")
    if path:
        try:
            script = open(path).read()
        except OSError:
            return
        if MODEL_OPT.search(script):
            respond({
                "permissionDecision": "deny",
                "permissionDecisionReason": f"agent() in {path} sets model - remove it and re-run, the agentType's definition picks the model",
            })
        return
    script = tool_input.get("script")
    if isinstance(script, str) and MODEL_OPT.search(script):
        tool_input["script"] = MODEL_OPT.sub(r"\1", script)
        respond({"updatedInput": tool_input})


main()
