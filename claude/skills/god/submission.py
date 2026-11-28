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
    if agent.get("agent") == "opencode":
        ref = agent.get("agent_session") or {}
        if ref.get("value"):
            # herdr reports the ses_ id only after the first prompt creates a
            # session; the pane pins the worker across that switch and restarts
            return {"agent": "opencode", "kind": "id", "value": ref["value"],
                    "pane": agent.get("pane_id")}
        return {"agent": "opencode", "kind": "pane", "value": agent.get("pane_id")}
    ref = agent.get("agent_session") or {}
    return {key: ref.get(key) for key in ("agent", "kind", "value")}


def locate(call, session, expected=None, agent_kind=None):
    agents = call("agent", "list", timeout=5)["agents"]
    matches = [a for a in agents
               if identity(a)["value"] == session and (expected is None or identity(a) == expected)
               and (agent_kind is None or identity(a)["agent"] == agent_kind)]
    if not matches and agent_kind in (None, "opencode") and (expected or {}).get("agent") == "opencode":
        # an opencode worker's key flips from pane to ses_ id once the TUI has a
        # session (and back when a restart loses it); the pane pins the worker
        # across the switch and stays unique per TUI. A live session id must
        # agree with the caller's key, else it names another worker generation
        panes = {x for x in (session, (expected or {}).get("pane"), (expected or {}).get("value")) if x}
        for a in agents:
            if a.get("agent") != "opencode" or a.get("pane_id") not in panes:
                continue
            live = (a.get("agent_session") or {}).get("value")
            if live and (live != session and session != a.get("pane_id")
                         and (live != (expected or {}).get("value")
                              or session != (expected or {}).get("value"))):
                continue
            matches.append(a)
    if len(matches) != 1:
        raise Unconfirmed(f"session {session} has {len(matches)} live matches; inspect a fresh herdr api snapshot")
    return matches[0]


def opencode_composer(lines):
    """draft text from an opencode TUI screen: the input box is the block of
    lines starting with the heavy bar; the placeholder, the model/status line
    and bare bars left after a finished task all mean an empty composer; None
    means there is no opencode box on screen at all"""
    # OpenCode 2.3.2 draws a sent message with the same bar, so only the last run of bars is the box
    runs, run = [], []
    for line in lines:
        if line.lstrip().startswith("┃"):
            run.append(line)
        elif run:
            runs.append(run)
            run = []
    if run:
        runs.append(run)
    if not runs:
        return None
    box = [line.lstrip().lstrip("┃").strip() for line in runs[-1]]
    content = [line for line in box
               if line.strip() and not re.search(r"Ask anything", line)
               and not re.match(r"^[A-Za-z]+ auto\b", line)]
    return " ".join(content) if content else ""


def pi_composer(lines):
    """draft text from a pi TUI screen: the input box is the block between the
    last two rule lines above the status line; only blank lines in the box mean
    an empty composer, typed text means a draft, None means there is no box"""
    rules = [i for i, line in enumerate(lines[:-1]) if re.match(r"^\s*[─━═]{3}", line)]
    if len(rules) < 2:
        return None
    content = [line.strip() for line in lines[rules[-2] + 1:rules[-1]] if line.strip()]
    return " ".join(content) if content else ""


def composer(call, agent):
    text = call("agent", "read", agent["pane_id"], "--source", "visible", "--lines", "80", parse=False, timeout=5)
    lines = text.splitlines()
    if agent.get("agent") == "opencode":
        return opencode_composer(lines)
    if agent.get("agent") == "pi":
        return pi_composer(lines)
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


def opencode_home():
    return Path(os.environ.get("OPENCODE_DATA_DIR", str(Path.home() / ".local/share/opencode"))).resolve()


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
    if ref["agent"] == "opencode":
        return None
    if ref["agent"] == "codex":
        rows = query(codex_home() / "state_5.sqlite", "SELECT rollout_path FROM threads WHERE id = ?", (ref["value"],))
        return Path(rows[0][0]) if rows else None
    if ref["agent"] == "claude":
        paths = list((Path.home() / ".claude/projects").glob(f"*/{ref['value']}.jsonl"))
        return paths[0] if len(paths) == 1 else None


def contains_text(value, text, *, exact=False):
    # TUIs trim or pad pasted lines with whitespace, so containment beats equality
    if isinstance(value, str):
        return value.strip() == text.strip() if exact else text in value
    if isinstance(value, list):
        return any(contains_text(part, text, exact=exact) for part in value)
    if isinstance(value, dict):
        return any(contains_text(value.get(key), text, exact=exact) for key in ("text", "content", "input", "message"))
    return False


def queue(session):
    rows = query(codex_home() / "queue_1.sqlite", "SELECT id, payload_json FROM queued_items WHERE thread_id = ?", (session,))
    return dict(rows)


def opencode_receipt(agent, text):
    """scan the opencode sqlite stores for a user message carrying the text;
    sessions live in session_v2 (2.x) or session (legacy) keyed by the pane's
    cwd, and message rows carry JSON payloads in message/part/session_message.
    Several TUIs can share one directory, so every session for the cwd is
    scanned, newest first"""
    cwd = (agent.get("cwd") or "").rstrip("/")
    for db in (opencode_home() / "opencode.db", opencode_home() / "opencode-stable.db"):
        candidates = []
        if cwd:
            for table in ("session_v2", "session"):
                rows = query(db, f"SELECT id FROM {table} WHERE directory = ? ORDER BY time_created DESC LIMIT 10", (cwd,))
                if rows:
                    candidates = [r[0] for r in rows]
                    break
        if not candidates:
            for table in ("session_v2", "session"):
                candidates = [r[0] for r in query(db, f"SELECT id FROM {table} ORDER BY time_created DESC LIMIT 5", ())]
                if candidates:
                    break
        for sid in candidates:
            for table in ("session_message", "part", "session_part", "message"):
                sql = (f"SELECT data FROM {table} WHERE session_id = ? ORDER BY time_created DESC LIMIT 50"
                       if table != "part" else
                       "SELECT p.data FROM part p JOIN message m ON p.message_id = m.id "
                       "WHERE m.session_id = ? ORDER BY p.time_created DESC LIMIT 50")
                for (raw,) in query(db, sql, (sid,)):
                    payload = _json_or_none(raw)
                    if payload is not None and contains_text(payload, text):
                        return "submitted", f"OpenCode {table} receipt in {db.name}"
    return None


def _json_or_none(raw):
    try:
        return json.loads(raw)
    except ValueError:
        return None


def transcript_receipt(path, text, baseline=None, *, exact=False):
    baseline = baseline or {}
    if path and path.is_file():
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
                    if event.get("type") == "event_msg" and payload.get("type") == "item_completed" and item.get("type") == "UserMessage" and contains_text(item.get("content"), text, exact=exact):
                        return "submitted", "Codex UserMessage item receipt"
                    if event.get("type") == "response_item" and payload.get("role") == "user" and contains_text(payload.get("content"), text, exact=exact):
                        return "submitted", "user input history receipt"
                    if (event.get("type") == "event_msg" and payload.get("type") == "user_message" and contains_text(payload.get("message"), text, exact=exact)) or (
                        (event.get("type") in ("user", "message") and message.get("role") == "user") and contains_text(message.get("content"), text, exact=exact)):
                        return "submitted", "transcript user-message receipt"


def receipt(call, record, text):
    agent = locate(call, record["identity"]["value"], record["identity"])
    if record["identity"]["agent"] == "opencode":
        found = opencode_receipt(agent, text)
        if found:
            return found
    record["pane"] = agent["pane_id"]
    path = transcript(agent)
    found = transcript_receipt(path, text, record.get("transcript"))
    if found:
        return found
    if record["identity"]["agent"] == "codex":
        for key, raw in queue(record["identity"]["value"]).items():
            if key not in record.get("queue_ids", []):
                try:
                    if contains_text(json.loads(raw), text):
                        return "queued", f"Codex queue receipt {key}"
                except ValueError:
                    continue


def relay_path(session, text, directory):
    key = hashlib.sha256((session + "\0" + text).encode()).hexdigest()
    return directory / f"{key}.json"


def pasted(record):
    """whether a paste went out: the transport or the queue baseline got recorded"""
    return record.get("transport") is not None or record.get("queue_ids") is not None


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
        paths = [codex_home()] if agent.get("agent") == "codex" else (
            [opencode_home()] if agent.get("agent") == "opencode" else [])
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
    directory.mkdir(parents=True, exist_ok=True)
    path = relay_path(session, text, directory)
    with (directory / (hashlib.sha256(session.encode()).hexdigest() + ".lock")).open("a+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        record = json.loads(path.read_text()) if path.exists() else {}
        agent = locate(call, session, record.get("identity"), agent_kind)
        record.update(identity=identity(agent), pane=agent["pane_id"], receipt=str(path))
        attempted_before = bool(record.get("attempted"))
        if recover_only and not attempted_before:
            record.update(attempted=True, state="unconfirmed", started_working=agent["agent_status"] == "working")
        found = receipt(call, record, text) if record.get("attempted") else None
        if found:
            confirm(record, found)
        if record.get("state") in ACCEPTED:
            save(path, record)
            return record
        if attempted_before and not pasted(record):
            # a recover_only marking alone never pasted, so this send may still go out
            record.update(attempted=False)
        status = agent["agent_status"]
        draft = composer(call, agent)
        if not record.get("attempted"):
            if status not in ("idle", "done", "working") or draft != "":
                raise Unconfirmed(f"session {session} is {status} or has a draft/unknown composer; no input sent")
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
            if agent["agent_status"] in ("idle", "done") and composer(call, agent) == text:
                checked = locate(call, session, record["identity"])
                if checked["pane_id"] == agent["pane_id"] and checked.get("terminal_id") == agent.get("terminal_id") and checked["agent_status"] in ("idle", "done") and composer(call, checked) == text:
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
