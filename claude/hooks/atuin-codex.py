import json
import os
import subprocess
import sys
import tempfile


def main():
    payload = sys.stdin.buffer.read()
    if not payload.strip():
        return 0
    event = json.loads(payload)
    command = ["timeout", "-k", "1", "5", "atuin-agents", "hook", "codex"]
    if event.get("hook_event_name") == "PostToolUse" and event.get("tool_use_id"):
        # A unique call ID lets completion finish independently after its synchronous start
        if hasattr(os, "memfd_create"):
            stream = os.fdopen(os.memfd_create("atuin-hook"), "w+b")
        else:
            stream = tempfile.TemporaryFile()
        with stream:
            stream.write(payload)
            stream.seek(0)
            subprocess.Popen(command, stdin=stream, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                             start_new_session=True)
        return 0
    status = subprocess.run(command, input=payload).returncode
    return 0 if status in (124, 137, -9) else status


if __name__ == "__main__":
    sys.exit(main())
