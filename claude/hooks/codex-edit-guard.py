#!/usr/bin/env python3
import json
import os
from pathlib import Path
import subprocess
import sys
import time

BUDGET = 17
STATE = {"files": 0}


def patch_files(patch, cwd):
    lines = patch.strip().splitlines()
    if not lines or lines[0] != "*** Begin Patch" or lines[-1] != "*** End Patch":
        raise ValueError("invalid patch envelope")
    i = 1
    while i < len(lines) - 1:
        header = lines[i]
        i += 1
        if header.startswith("*** Delete File: "):
            continue
        if header.startswith("*** Add File: "):
            path = cwd / header.removeprefix("*** Add File: ")
            added = []
            while i < len(lines) and lines[i].startswith("+"):
                added.append(lines[i][1:])
                i += 1
            content = "\n".join(added) + ("\n" if added else "")
            yield {"file_path": str(path), "content": content}, content
            continue
        if not header.startswith("*** Update File: "):
            raise ValueError(f"unexpected patch header: {header}")
        source = cwd / header.removeprefix("*** Update File: ")
        path = source
        if lines[i].startswith("*** Move to: "):
            path = cwd / lines[i].removeprefix("*** Move to: ")
            i += 1
        before = source.read_text().splitlines()
        after, added, cursor = [], [], 0
        while i < len(lines) and not lines[i].startswith("*** "):
            anchor = lines[i]
            if anchor != "@@" and not anchor.startswith("@@ "):
                raise ValueError("missing patch hunk marker")
            i += 1
            if anchor.startswith("@@ "):
                anchor_text = anchor[3:]
                if cursor >= len(before) or before[cursor] != anchor_text:
                    cursor_end = next((n + 1 for n in range(cursor, len(before)) if before[n] == anchor_text), None)
                    if cursor_end is None:
                        raise ValueError("patch anchor not found")
                    after.extend(before[cursor:cursor_end])
                    cursor = cursor_end
            old, new = [], []
            while i < len(lines) and not lines[i].startswith(("@@", "*** ")):
                line = lines[i] or " "
                if line[0] in " -":
                    old.append(line[1:])
                if line[0] in " +":
                    new.append(line[1:])
                if line[0] == "+":
                    added.append(line[1:])
                if line[0] not in " +-":
                    raise ValueError("invalid patch hunk line")
                i += 1
            eof = lines[i] == "*** End of File"
            if eof:
                i += 1
            positions = range(cursor, len(before) - len(old) + 1) if old else [len(before)]
            if eof:
                positions = [len(before) - len(old)]
            match = None
            for trim in (lambda s: s, str.rstrip, str.strip):
                match = next((n for n in positions if n >= cursor and
                              list(map(trim, before[n:n + len(old)])) == list(map(trim, old))), None)
                if match is not None:
                    break
            if match is None:
                raise ValueError("patch context not found")
            after.extend(before[cursor:match])
            after.extend(new)
            cursor = match + len(old)
        after.extend(before[cursor:])
        content = "\n".join(after) + ("\n" if after else "")
        yield {"file_path": str(path), "source_path": str(source), "content": content}, "\n".join(added)


def run_guard(command, payload, deadline):
    remaining = deadline - time.monotonic()
    guard = Path(command[1]).name
    if remaining <= 0:
        raise RuntimeError(f"patch validation deadline reached before {guard}")
    try:
        result = subprocess.run(command, input=json.dumps(payload), text=True, capture_output=True, timeout=remaining)
    except subprocess.TimeoutExpired as error:
        raise RuntimeError(f"{guard} used up the last {remaining:.1f}s of the {BUDGET}s patch budget over {STATE['files']} files") from error
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or "edit guard failed")
    if result.stdout.strip():
        output = json.loads(result.stdout)
        if output.get("hookSpecificOutput", {}).get("permissionDecision") == "deny":
            print(json.dumps(output))
            return True
    return False


def main():
    deadline = time.monotonic() + BUDGET
    payload = json.load(sys.stdin)
    cwd = Path(payload.get("cwd") or os.getcwd()).resolve()
    guards = Path(__file__).resolve().parent
    tool_input = payload.get("tool_input") or {}
    command = tool_input.get("command")
    if command is None:
        command = tool_input.get("input")
    if isinstance(command, list):
        # codex apply_patch arrives as argv: ["apply_patch", "<envelope>"]
        parts = [str(part) for part in command]
        command = parts[1] if len(parts) > 1 and parts[0].endswith("apply_patch") else " ".join(parts)
    if not isinstance(command, str) or not command.strip():
        return
    files = list(patch_files(command, cwd))
    STATE["files"] = len(files)
    inputs = [tool_input for tool_input, _ in files]
    if inputs and run_guard(["bun", str(guards / "comment-guard.ts"), "--batch"], inputs, deadline):
        return
    for tool_input, added in files:
        event = {**payload, "tool_input": tool_input}
        flake_event = {**payload, "tool_input": {"file_path": tool_input["file_path"], "content": added}}
        if run_guard(["bash", str(guards / "no-path-flake.sh")], flake_event, deadline):
            return
        root = next((p for p in Path(tool_input["file_path"]).parents if (p / ".git").exists()), None)
        if root and (root / "ci/prose_lint.py").is_file():
            if run_guard(["python3", str(root / "ci/prose_lint.py"), "--hook"], event, deadline):
                return


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, IndexError, AttributeError, RuntimeError, subprocess.TimeoutExpired) as error:
        print(f"Codex edit guard: {error}", file=sys.stderr)
        sys.exit(2)
