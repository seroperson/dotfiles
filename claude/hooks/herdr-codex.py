#!/usr/bin/env python3
from contextlib import closing
import json
import os
from pathlib import Path
import re
import signal
import sqlite3
import subprocess
import sys
import time


SESSION = re.compile(r"rollout-.*-([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})\.jsonl$")


class LifecycleTimeout(Exception):
    pass


def lifecycle_timeout(signum, frame):
    raise LifecycleTimeout


def owned_sessions(proc=Path("/proc"), session=None):
    sessions = []
    try:
        processes = list(proc.iterdir())
    except OSError:
        return sessions
    for process in processes:
        if not process.name.isdigit():
            continue
        try:
            args = process.joinpath("cmdline").read_bytes().split(b"\0")
            if Path(os.fsdecode(args[0])).name != "codex":
                continue
            if any(arg in args[1:] for arg in (b"app-server", b"exec", b"review", b"--remote")):
                continue
            env = dict(part.split(b"=", 1) for part in process.joinpath("environ").read_bytes().split(b"\0") if b"=" in part)
            pane = os.fsdecode(env.get(b"HERDR_PANE_ID", b""))
            sock = os.fsdecode(env.get(b"HERDR_SOCKET_PATH", b""))
            if env.get(b"HERDR_ENV") != b"1" or not pane or not sock:
                continue
            roots = set()
            for fd in process.joinpath("fd").iterdir():
                try:
                    path = fd.readlink()
                    match = SESSION.fullmatch(path.name)
                    if not match or (session is not None and match[1] != session):
                        continue
                    with path.open() as stream:
                        meta = json.loads(stream.readline())
                    payload = meta.get("payload", {})
                    if meta.get("type") == "session_meta" and payload.get("source") in ("cli", "vscode") and payload.get("id") == match[1]:
                        roots.add(match[1])
                except (OSError, ValueError, AttributeError):
                    continue
            if len(roots) == 1:
                home = Path(os.fsdecode(env.get(b"CODEX_HOME", os.fsencode(Path.home() / ".codex")))).resolve()
                sessions.append((pane, sock, roots.pop(), home))
        except (OSError, ValueError, IndexError):
            continue
    return [entry for entry in sessions if sum(other[:2] == entry[:2] for other in sessions) == 1]


def report(pane, sock, session):
    env = {**os.environ, "HERDR_SOCKET_PATH": sock}
    result = subprocess.run(["herdr", "pane", "get", pane], env=env, capture_output=True, text=True, timeout=2, check=False)
    if result.returncode:
        return False
    try:
        current = json.loads(result.stdout)["result"]["pane"]
    except (ValueError, KeyError, TypeError):
        return False
    if current.get("agent") not in (None, "codex"):
        return False
    identity = current.get("agent_session") or {}
    if identity.get("agent") == "codex" and identity.get("value") == session:
        return True
    args = ["herdr", "pane", "report-agent-session", pane, "--source", "herdr:codex", "--agent", "codex", "--seq", str(time.time_ns()), "--agent-session-id", session]
    return subprocess.run(args, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=2, check=False).returncode == 0


def session_name(session, home):
    state = home / "state_5.sqlite"
    try:
        with closing(sqlite3.connect(state.as_uri() + "?mode=ro", uri=True, timeout=0.1)) as db:
            row = db.execute("SELECT name FROM threads WHERE id = ?", (session,)).fetchone()
        return (row[0] or "") if row else ""
    except (sqlite3.Error, ValueError):
        return ""


def main():
    action = sys.argv[1] if len(sys.argv) > 1 else ""
    if action == "name":
        if len(sys.argv) != 4:
            raise SystemExit(1)
        for pane, sock, session, home in owned_sessions(session=sys.argv[2]):
            if session == sys.argv[2] and pane == sys.argv[3] and sock == os.environ.get("HERDR_SOCKET_PATH"):
                print(session_name(session, home))
                return
        raise SystemExit(1)
    if action not in ("session", "scan", "stop"):
        return
    payload = {}
    if action != "scan":
        try:
            payload = json.load(sys.stdin)
        except (ValueError, OSError):
            return
        if not isinstance(payload, dict) or payload.get("agent_id"):
            return
        if not isinstance(payload.get("session_id"), str) or not payload["session_id"]:
            return
    for pane, sock, session, home in owned_sessions(session=payload.get("session_id") if action != "scan" else None):
        if action != "scan" and payload.get("session_id") != session:
            continue
        try:
            reported = report(pane, sock, session)
        except (OSError, subprocess.TimeoutExpired):
            continue
        if action == "stop" and reported:
            env = {**os.environ, "HERDR_ENV": "1", "HERDR_PANE_ID": pane, "HERDR_SOCKET_PATH": sock}
            subprocess.run(["sh", str(Path(__file__).with_name("herdr-tab-name.sh"))], input=json.dumps(payload), text=True, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3, check=False)


if __name__ == "__main__":
    try:
        if sys.argv[1:2] in (["session"], ["stop"]):
            signal.signal(signal.SIGALRM, lifecycle_timeout)
            signal.alarm(7)
        main()
    except LifecycleTimeout:
        print(json.dumps({"systemMessage": f"Herdr {sys.argv[1]} hook timed out after 7s"}))
    except (OSError, subprocess.TimeoutExpired):
        pass
