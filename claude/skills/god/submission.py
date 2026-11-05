from contextlib import closing
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import select
import sqlite3
import time


ACCEPTED = ("submitted", "queued", "accepted_while_busy")


class Unconfirmed(Exception):
    pass


def identity(agent):
    ref = agent.get("agent_session") or {}
    return {key: ref.get(key) for key in ("agent", "kind", "value")}


def locate(call, session, expected=None, agent_kind=None):
    matches = [a for a in call("agent", "list", timeout=5)["agents"]
               if identity(a)["value"] == session and (expected is None or identity(a) == expected)
               and (agent_kind is None or identity(a)["agent"] == agent_kind)]
    if len(matches) != 1:
        raise Unconfirmed(f"session {session} has {len(matches)} live matches; inspect a fresh herdr api snapshot")
    return matches[0]


def composer(call, agent):
    text = call("agent", "read", agent["pane_id"], "--source", "visible", "--lines", "80", parse=False, timeout=5)
    lines = text.splitlines()
    indexes = [i for i, line in enumerate(lines) if re.match(r"^\s*[›❯](?: |$)", line)]
    if not indexes:
        return None
    i = indexes[-1]
    first = re.sub(r"^\s*[›❯] ?", "", lines[i])
    rest = []
    for line in lines[i + 1:]:
        if not line.strip() or re.match(r"^\s*[─━═]{3}", line):
            break
        if not line.startswith("  "):
            return None
        rest.append(line[2:])
    if rest:
        return None
    if agent.get("agent") == "codex" and first == "Ask Codex to do anything":
        return ""
    return first.rstrip()


def codex_home():
    return Path(os.environ.get("CODEX_HOME", str(Path.home() / ".codex"))).resolve()


def query(path, sql, params):
    try:
        with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=0.1)) as db:
            return db.execute(sql, params).fetchall()
    except (sqlite3.Error, ValueError):
        return []


def transcript(agent):
    ref = identity(agent)
    if ref["kind"] == "path":
        return Path(ref["value"])
    if ref["agent"] == "codex":
        rows = query(codex_home() / "state_5.sqlite", "SELECT rollout_path FROM threads WHERE id = ?", (ref["value"],))
        return Path(rows[0][0]) if rows else None
    if ref["agent"] == "claude":
        paths = list((Path.home() / ".claude/projects").glob(f"*/{ref['value']}.jsonl"))
        return paths[0] if len(paths) == 1 else None


def contains_text(value, text):
    if isinstance(value, str):
        return value == text
    if isinstance(value, list):
        return any(contains_text(part, text) for part in value)
    if isinstance(value, dict):
        return any(contains_text(value.get(key), text) for key in ("text", "content", "input", "message"))
    return False


def queue(session):
    rows = query(codex_home() / "queue_1.sqlite", "SELECT id, payload_json FROM queued_items WHERE thread_id = ?", (session,))
    return dict(rows)


def receipt(call, record, text):
    agent = locate(call, record["identity"]["value"], record["identity"])
    record["pane"] = agent["pane_id"]
    path = transcript(agent)
    if path and path.is_file():
        baseline = record.get("transcript") or {}
        stat = path.stat()
        if not baseline or (str(path) == baseline["path"] and stat.st_ino == baseline["inode"] and stat.st_size >= baseline["offset"]):
            with path.open("rb") as stream:
                stream.seek(baseline.get("offset", 0))
                for line in stream:
                    try:
                        event = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(event, dict):
                        continue
                    payload = event.get("payload") or {}
                    message = event.get("message") or {}
                    item = payload.get("item") or {}
                    if event.get("type") == "event_msg" and payload.get("type") == "item_completed" and item.get("type") == "UserMessage" and contains_text(item.get("content"), text):
                        return "submitted", "Codex UserMessage item receipt"
                    if event.get("type") == "response_item" and payload.get("role") == "user" and contains_text(payload.get("content"), text):
                        return "submitted", "user input history receipt"
                    if (event.get("type") == "event_msg" and payload.get("type") == "user_message" and contains_text(payload.get("message"), text)) or (
                        (event.get("type") in ("user", "message") and message.get("role") == "user") and contains_text(message.get("content"), text)):
                        return "submitted", "transcript user-message receipt"
    if record["identity"]["agent"] == "codex":
        for key, raw in queue(record["identity"]["value"]).items():
            if key not in record.get("queue_ids", []):
                try:
                    if contains_text(json.loads(raw), text):
                        return "queued", f"Codex queue receipt {key}"
                except ValueError:
                    continue


def save(path, record):
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(record, indent=2) + "\n")
    temp.replace(path)


def confirm(record, found):
    state, evidence = found
    if state == "submitted" and record.get("started_working"):
        state = "accepted_while_busy"
    record.update(state=state, evidence=evidence)
    record.pop("next", None)


def wait_receipt(call, record, text):
    fd = -1
    try:
        libc = ctypes.CDLL(None)
        fd = libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
        agent = locate(call, record["identity"]["value"], record["identity"])
        path = transcript(agent)
        paths = [codex_home()] if agent.get("agent") == "codex" else []
        if path:
            paths.append(path.parent)
        watching = False
        for directory in paths:
            watching = (libc.inotify_add_watch(fd, os.fsencode(directory), 0x00000002 | 0x00000008 | 0x00000100 | 0x00000080) >= 0) or watching
        if not watching:
            return receipt(call, record, text)
        deadline = time.monotonic() + 2
        while True:
            found = receipt(call, record, text)
            if found:
                return found
            remaining = deadline - time.monotonic()
            if fd < 0 or remaining <= 0 or not select.select([fd], [], [], remaining)[0]:
                return None
            os.read(fd, 65536)
    except (AttributeError, OSError):
        return receipt(call, record, text)
    finally:
        if fd >= 0:
            os.close(fd)


def submit(call, session, text, directory, recover_only=False, agent_kind=None):
    if not session or not text.strip():
        raise Unconfirmed("an exact session ID and a non-empty message are required")
    key = hashlib.sha256((session + "\0" + text).encode()).hexdigest()
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / f"{key}.json"
    with (directory / (hashlib.sha256(session.encode()).hexdigest() + ".lock")).open("a+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        record = json.loads(path.read_text()) if path.exists() else {}
        agent = locate(call, session, record.get("identity"), agent_kind)
        record.update(identity=identity(agent), pane=agent["pane_id"], receipt=str(path))
        if recover_only and not record.get("attempted"):
            record.update(attempted=True, state="unconfirmed", started_working=agent["agent_status"] == "working")
        found = receipt(call, record, text) if record.get("attempted") else None
        if found:
            confirm(record, found)
        if record.get("state") in ACCEPTED:
            save(path, record)
            return record
        status = agent["agent_status"]
        draft = composer(call, agent)
        if not record.get("attempted"):
            if status not in ("idle", "done", "working") or (agent.get("focused") and status != "working") or draft != "":
                raise Unconfirmed(f"session {session} is {status}, focused, or has a draft/unknown composer; no input sent")
            source = transcript(agent)
            baseline = None
            if source and source.is_file():
                stat = source.stat()
                baseline = {"path": str(source), "inode": stat.st_ino, "offset": stat.st_size}
            record.update(attempted=True, state="unconfirmed", transcript=baseline, queue_ids=list(queue(session)), started_working=status == "working")
            save(path, record)
            try:
                args = ("--wait", "--until", "working", "--until", "blocked", "--timeout", "6000") if status != "working" else ()
                response = call("agent", "prompt", agent["pane_id"], text, *args, timeout=10)
                after = response.get("agent") or {}
                if identity(after) != record["identity"] or after.get("terminal_id") != agent.get("terminal_id"):
                    raise Unconfirmed("recipient identity changed during submission")
                record["transport"] = "prompt text and Enter written"
            except Exception as error:
                record["transport"] = str(error)
            save(path, record)
        found = wait_receipt(call, record, text)
        if found:
            confirm(record, found)
        if record["state"] == "unconfirmed" and not record.get("recovery_attempted"):
            agent = locate(call, session, record["identity"])
            if agent["agent_status"] in ("idle", "done") and not agent.get("focused") and composer(call, agent) == text:
                checked = locate(call, session, record["identity"])
                if checked["pane_id"] == agent["pane_id"] and checked.get("terminal_id") == agent.get("terminal_id") and checked["agent_status"] in ("idle", "done") and not checked.get("focused") and composer(call, checked) == text:
                    record["recovery_attempted"] = True
                    record["pane"] = checked["pane_id"]
                    save(path, record)
                    try:
                        call("agent", "send-keys", checked["pane_id"], "right", "enter", timeout=5)
                        found = wait_receipt(call, record, text)
                        if found:
                            confirm(record, found)
                    except Exception as error:
                        record["recovery_error"] = str(error)
        if record["state"] == "unconfirmed":
            record["next"] = f"Inspect session {session}'s draft and queue; do not paste again. Re-run the same relay to check its receipt. If this exact message remains in an idle composer, submit it once manually"
            if record.get("started_working"):
                record["evidence"] = "recipient was busy; queue acceptance is not yet confirmed and the older turn is not a receipt"
        save(path, record)
        return record
