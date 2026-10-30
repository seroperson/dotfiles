# Converts a claude session jsonl into a codex rollout so codex resume can
# pick it up by the same session id; dialogue text only, tool traffic dropped
import json
import sys
import uuid
from copy import deepcopy
from datetime import datetime, timezone
from pathlib import Path

CODEX_SESSIONS = Path.home() / ".codex" / "sessions"
TRUNCATE = 4000


def fail(message):
    sys.exit(f"codexcr: {message}")


def epoch_ms(ts):
    if ts:
        try:
            return int(datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp() * 1000)
        except ValueError:
            pass
    return int(datetime.now(timezone.utc).timestamp() * 1000)


def envelope(ordinal, kind, payload, ts_ms):
    return {
        "timestamp": datetime.fromtimestamp(ts_ms / 1000, timezone.utc).strftime(
            "%Y-%m-%dT%H:%M:%S.000Z"
        ),
        "ordinal": ordinal,
        "type": kind,
        "payload": payload,
    }


def text_of(entry):
    content = entry.get("message", {}).get("content")
    if isinstance(content, str):
        return content
    return "\n\n".join(
        b.get("text", "") for b in content or [] if b.get("type") == "text"
    )


def harvest_templates():
    # codex 0.165 projects TUI history from task/turn/item events; the payload
    # shapes carry fields the projector expects, so copy them from a real rollout
    wanted = ("turn_context", "task_started", "task_complete")
    templates = {}
    newest = sorted(
        CODEX_SESSIONS.glob("*/*/*/rollout-*.jsonl"),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )
    for p in newest:
        if len(templates) == len(wanted):
            break
        try:
            lines = p.open()
        except OSError:
            continue
        with lines:
            for line in lines:
                try:
                    rec = json.loads(line)
                except json.JSONDecodeError:
                    continue
                key = rec["payload"].get("type") if rec.get("type") == "event_msg" else rec.get("type")
                if key in wanted and key not in templates:
                    payload = deepcopy(rec["payload"])
                    if key == "task_complete":
                        payload["error"] = None
                        payload["last_agent_message"] = None
                    templates[key] = payload
    return templates


def main():
    if len(sys.argv) != 2:
        fail("usage: import-claude-codex.py <session.jsonl>")
    source = Path(sys.argv[1]).expanduser().resolve()
    if not source.is_file():
        fail(f"file not found: {source}")

    entries = []
    for line in source.read_text(errors="replace").splitlines():
        try:
            e = json.loads(line)
        except json.JSONDecodeError:
            continue
        if e.get("type") in ("user", "assistant") and not e.get("isSidechain"):
            entries.append(e)
    # parentUuid chains fork on synthetic records, so the active branch is the
    # linear file order, the same read claude's own resume uses
    branch = entries
    if not branch:
        fail(f"no importable turns in {source}")

    sid = source.stem
    start_ms = epoch_ms(branch[0].get("timestamp"))
    cwd = next((e.get("cwd") for e in branch if e.get("cwd")), str(source.parent))

    target = CODEX_SESSIONS / datetime.fromtimestamp(start_ms / 1000, timezone.utc).strftime("%Y/%m/%d")
    existing = target / (
        "rollout-"
        + datetime.fromtimestamp(start_ms / 1000, timezone.utc).strftime("%Y-%m-%dT%H-%M-%S")
        + f"-{sid}.jsonl"
    )
    if existing.is_file():
        print(sid)
        return

    templates = harvest_templates()
    meta = {}
    for p in sorted(
        CODEX_SESSIONS.glob("*/*/*/rollout-*.jsonl"),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    ):
        try:
            first = json.loads(p.open().readline())
        except (OSError, json.JSONDecodeError):
            continue
        if first.get("type") == "session_meta":
            meta = dict(first["payload"])
            break
    meta.update(
        {
            "session_id": sid,
            "id": sid,
            "timestamp": datetime.fromtimestamp(start_ms / 1000, timezone.utc).strftime(
                "%Y-%m-%dT%H:%M:%S.000Z"
            ),
            "cwd": cwd,
            "runtime_workspace_roots": [cwd],
        }
    )

    records = [envelope(0, "session_meta", meta, start_ms)]
    state = {"n": 0, "turn": None, "items": 0, "last_agent": None, "turn_start": None}

    def add(kind, payload, ts_ms):
        state["n"] += 1
        records.append(envelope(state["n"], kind, payload, ts_ms))

    def open_turn(ts_ms):
        tid = str(uuid.uuid4())
        state["turn"] = tid
        state["items"] = 0
        state["last_agent"] = None
        state["turn_start"] = ts_ms
        started = deepcopy(templates.get("task_started", {}))
        started.update(
            {
                "turn_id": tid,
                "root_turn_id": tid,
                "started_at": ts_ms // 1000,
            }
        )
        if isinstance(started.get("turn_attribution"), dict):
            started["turn_attribution"].update(
                {"turn_id": tid, "root_turn_id": tid, "turn_trigger": "user"}
            )
        add("event_msg", started, ts_ms)
        ctx = deepcopy(
            templates.get(
                "turn_context",
                {
                    "turn_id": None,
                    "root_turn_id": None,
                    "disabled_plugin_ids": [],
                    "approval_policy": "never",
                    "approvals_reviewer": "user",
                    "sandbox_policy": {"type": "danger-full-access"},
                    "permission_profile": {"type": "disabled"},
                },
            )
        )
        ctx.update({"turn_id": tid, "root_turn_id": tid, "cwd": cwd})
        add("turn_context", ctx, ts_ms)

    def close_turn(ts_ms):
        if not state["turn"]:
            return
        done = deepcopy(templates.get("task_complete", {}))
        done.update(
            {
                "turn_id": state["turn"],
                "root_turn_id": state["turn"],
                "last_agent_message": state["last_agent"],
                "error": None,
                "started_at": state["turn_start"] // 1000,
                "completed_at": ts_ms // 1000,
                "duration_ms": max(ts_ms - state["turn_start"], 0),
            }
        )
        add("event_msg", done, ts_ms)
        state["turn"] = None

    for e in branch:
        ts = epoch_ms(e.get("timestamp"))
        text = text_of(e).strip()
        if not text:
            continue
        clipped = text[:TRUNCATE]
        if e["type"] == "user":
            close_turn(ts)
            open_turn(ts)
            state["items"] += 1
            add(
                "response_item",
                {
                    "type": "message",
                    "id": f"msg_{e.get('uuid', state['n'])}",
                    "role": "user",
                    "content": [{"type": "input_text", "text": clipped}],
                },
                ts,
            )
            add(
                "event_msg",
                {
                    "type": "item_completed",
                    "thread_id": sid,
                    "turn_id": state["turn"],
                    "item": {
                        "type": "UserMessage",
                        "id": e.get("uuid", f"user-{state['n']}"),
                        "client_id": None,
                        "content": [
                            {"type": "text", "text": clipped, "text_elements": []}
                        ],
                    },
                    "started_at_ms": ts,
                    "completed_at_ms": ts,
                },
                ts,
            )
        else:
            if not state["turn"]:
                open_turn(ts)
            state["items"] += 1
            msg_id = f"msg_{e.get('uuid', state['n'])}"
            add(
                "response_item",
                {
                    "type": "message",
                    "id": msg_id,
                    "role": "assistant",
                    "content": [{"type": "output_text", "text": clipped}],
                },
                ts,
            )
            add(
                "event_msg",
                {
                    "type": "item_completed",
                    "thread_id": sid,
                    "turn_id": state["turn"],
                    "item": {
                        "type": "AgentMessage",
                        "id": msg_id,
                        "content": [{"type": "Text", "text": clipped + "\n"}],
                        "phase": "commentary",
                    },
                    "started_at_ms": ts,
                    "completed_at_ms": ts,
                },
                ts,
            )
            state["last_agent"] = clipped
    close_turn(epoch_ms(branch[-1].get("timestamp")))
    if state["items"] == 0:
        fail(f"no importable turns in {source}")

    target.mkdir(parents=True, exist_ok=True)
    existing.write_text("".join(json.dumps(r) + "\n" for r in records))
    print(sid)


main()
