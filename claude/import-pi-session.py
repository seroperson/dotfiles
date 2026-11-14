import argparse
import json
import os
import re
import secrets
import string
import sys
import uuid
from datetime import datetime, timezone
from pathlib import Path

PI_SESSIONS = Path.home() / ".pi" / "agent" / "sessions"
OMP_SESSIONS = Path.home() / ".omp" / "agent" / "sessions"
CLAUDE_PROJECTS = Path.home() / ".claude" / "projects"
TRUNCATE = 4000
BASE62 = string.digits + string.ascii_letters
PROG = "claudecr"


def fail(message):
    sys.exit(f"{PROG}: {message}")


def resolve(source):
    if source.endswith(".jsonl"):
        path = Path(source).expanduser().resolve()
        if not path.is_file():
            fail(f"file not found: {path}")
        return path
    # pi and omp name files <timestamp>_<id>.jsonl and share the record format;
    # exact id wins, then the newest prefix match
    matches = []
    for base in (PI_SESSIONS, OMP_SESSIONS):
        for path in base.glob("*/*.jsonl"):
            session_id = path.stem.split("_", 1)[-1]
            if session_id == source:
                return path
            if session_id.startswith(source):
                matches.append(path)
    if not matches:
        fail(f"no pi session matches {source}")
    return max(matches, key=lambda p: p.stat().st_mtime)


def active_path(path):
    entries = []
    for line in path.read_text().splitlines():
        try:
            entry = json.loads(line)
        except json.JSONDecodeError:
            continue
        if entry.get("type") != "session" and "id" in entry:
            entries.append(entry)
    by_id = {e["id"]: e for e in entries}
    branch, current = [], entries[-1] if entries else None
    while current:
        branch.append(current)
        current = by_id.get(current.get("parentId"))
    branch.reverse()

    summary = None
    compactions = [i for i, e in enumerate(branch) if e["type"] == "compaction"]
    if compactions:
        at = compactions[-1]
        summary = branch[at].get("summary")
        first_kept = branch[at].get("firstKeptEntryId")
        kept = next((i for i, e in enumerate(branch[:at]) if e["id"] == first_kept), at)
        branch = branch[kept:at] + branch[at + 1 :]
    return branch, summary


def text_of(content):
    if isinstance(content, str):
        return content
    return "\n".join(b.get("text", "") for b in content or [] if b.get("type") in ("text", "input_text", "output_text", "Text"))


def parse_codex(path, strict):
    records, summary = [], None
    for line in path.read_text().splitlines():
        try:
            entry = json.loads(line)
        except json.JSONDecodeError:
            continue
        if entry.get("type") == "compacted":
            payload = entry.get("payload", {})
            summary = payload.get("message")
            records = [{"type": "response_item", "payload": item, "timestamp": entry.get("timestamp")}
                       for item in payload.get("replacement_history") or []]
        else:
            records.append(entry)
    canonical = any(e.get("type") == "response_item" and e.get("payload", {}).get("type") == "message"
                    and e["payload"].get("role") in ("user", "assistant") for e in records)
    turns, stats = [], {"toolCall": 0, "toolResult": 0}
    for entry in records:
        payload = entry.get("payload") or {}
        kind = payload.get("type")
        role, text = None, ""
        if entry.get("type") == "response_item":
            if kind == "message" and payload.get("role") in ("user", "assistant"):
                role, text = payload["role"], text_of(payload.get("content"))
            elif kind in ("function_call", "custom_tool_call", "function_call_output", "custom_tool_call_output"):
                output = kind.endswith("_output")
                stats["toolResult" if output else "toolCall"] += 1
                if strict:
                    role, text = "assistant", f"[codex {kind}] {json.dumps(payload)[:TRUNCATE]}"
        elif entry.get("type") == "event_msg" and not canonical:
            if kind in ("user_message", "agent_message"):
                role = "user" if kind == "user_message" else "assistant"
                text = payload.get("message", "")
            elif kind == "item_completed":
                item = payload.get("item") or {}
                if item.get("type") in ("UserMessage", "AgentMessage"):
                    role = "user" if item["type"] == "UserMessage" else "assistant"
                    text = text_of(item.get("content"))
        if role and text.strip():
            turns.append({"role": role, "text": text.strip(), "timestamp": entry.get("timestamp") or datetime.now(timezone.utc).isoformat(), "model": "codex"})
    return turns, stats, summary


def parse(branch, strict):
    turns, stats = [], {"toolCall": 0, "toolResult": 0}

    def add(role, text, entry, model=None):
        text = text.strip()
        if text:
            turns.append({"role": role, "text": text, "timestamp": entry["timestamp"], "model": model})

    for entry in branch:
        kind = entry["type"]
        if kind == "message":
            message = entry["message"]
            role = message.get("role")
            if role == "user":
                add("user", text_of(message.get("content")), entry)
            elif role == "assistant":
                model = message.get("model")
                for block in message.get("content") or []:
                    if block.get("type") == "text":
                        add("assistant", block.get("text", ""), entry, model)
                    elif block.get("type") == "toolCall":
                        stats["toolCall"] += 1
                        if strict:
                            arguments = json.dumps(block.get("arguments", {}))
                            add("assistant", f"[pi toolCall:{block.get('name')}] {arguments}", entry, model)
            elif role == "toolResult":
                stats["toolResult"] += 1
                if strict:
                    add("assistant", f"[pi toolResult]\n{text_of(message.get('content'))[:TRUNCATE]}", entry)
        elif kind == "branch_summary":
            add("user", f"[pi branch summary]\n{entry.get('summary', '')}", entry)
        elif kind == "custom_message" and strict:
            content = text_of(entry.get("content"))[:TRUNCATE]
            add("user", f"[pi {entry.get('customType')}]\n{content}", entry)
    return turns, stats


def write_claude(selected):
    cwd = os.getcwd()
    session_id = str(uuid.uuid4())
    project = CLAUDE_PROJECTS / re.sub(r"[^a-zA-Z0-9]", "-", cwd)
    project.mkdir(parents=True, exist_ok=True)

    parent = None
    with open(project / f"{session_id}.jsonl", "w") as out:
        for turn in selected:
            if turn["role"] == "user":
                message = {"role": "user", "content": turn["text"]}
            else:
                message = {
                    "id": f"msg_{uuid.uuid4().hex}",
                    "type": "message",
                    "role": "assistant",
                    "model": turn["model"] or "pi",
                    "content": [{"type": "text", "text": turn["text"]}],
                    "stop_reason": "end_turn",
                    "stop_sequence": None,
                    "usage": {"input_tokens": 0, "output_tokens": 0},
                }
            record = {
                "parentUuid": parent,
                "isSidechain": False,
                "type": turn["role"],
                "message": message,
                "uuid": str(uuid.uuid4()),
                "timestamp": turn["timestamp"],
                "userType": "external",
                "cwd": cwd,
                "sessionId": session_id,
            }
            out.write(json.dumps(record) + "\n")
            parent = record["uuid"]
    print(session_id)


def epoch_ms(stamp):
    try:
        return int(datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp() * 1000)
    except (AttributeError, ValueError):
        return 0


def opencode_id(prefix, ms, counter, descending=False):
    # OpenCode's own ids lead with the time, ascending for messages and inverted for sessions so they list newest first
    value = ms * 0x1000 + counter
    if descending:
        value = ~value
    return f"{prefix}_{value & 0xFFFFFFFFFFFF:012x}" + "".join(secrets.choice(BASE62) for _ in range(14))


def opencode_session(selected, source_kind, model):
    messages, last = [], 0
    for counter, turn in enumerate(selected, 1):
        ms = last = max(epoch_ms(turn["timestamp"]), last + 1)
        message = {"id": opencode_id("msg", ms, counter), "time": {"created": ms}, "type": turn["role"]}
        if turn["role"] == "user":
            message["text"] = turn["text"]
        else:
            message["time"]["completed"] = ms
            message.update(agent="build", model={"id": turn["model"] or source_kind, "providerID": source_kind}, content=[{"type": "text", "text": turn["text"]}], finish="stop")
        messages.append(message)
    first = messages[0]["time"]["created"]
    opener = next((turn["text"] for turn in selected[1:] if turn["role"] == "user"), source_kind)
    info = {
        "id": opencode_id("ses", first, 0, descending=True),
        # the server derives the real project from location
        "projectID": "global",
        "cost": 0,
        "tokens": {"input": 0, "output": 0, "reasoning": 0, "cache": {"read": 0, "write": 0}},
        "time": {"created": first, "updated": last},
        "title": f"{source_kind}: {opener.splitlines()[0][:60]}",
        "location": {"directory": os.getcwd()},
    }
    if model:
        provider, _, model_id = model.partition("/")
        info["model"] = {"id": model_id, "providerID": provider}
    return {"info": info, "messages": messages}


def main():
    parser = argparse.ArgumentParser(prog="claudecr")
    parser.add_argument("session", help="pi/omp session id or pi/omp/Codex .jsonl path")
    parser.add_argument("--mode", choices=["compact", "strict"], default="compact")
    parser.add_argument("--turns", type=int, default=60)
    parser.add_argument("--to", choices=["claude", "opencode"], default="claude")
    parser.add_argument("--model", help="provider/model an OpenCode import continues on, its configured default otherwise")
    args = parser.parse_args()
    if args.to == "opencode":
        global PROG
        PROG = "occr"

    source = resolve(args.session)
    source_kind = "pi"
    with source.open() as stream:
        for line in stream:
            try:
                first = json.loads(line)
            except json.JSONDecodeError:
                continue
            source_kind = "codex" if first.get("type") == "session_meta" else "pi"
            break
    if source_kind == "codex":
        turns, stats, summary = parse_codex(source, args.mode == "strict")
    else:
        branch, summary = active_path(source)
        turns, stats = parse(branch, args.mode == "strict")
    if not turns and not summary:
        fail(f"no importable turns in {source}")
    selected = turns[-min(max(args.turns, 1), 400) :]

    header = [
        f"Imported from {source_kind} session: {source}",
        f"Import mode: {args.mode}",
        f"Imported turns: {len(selected)} (total parsed: {len(turns)})",
        f"Observed tool activity in source: {stats['toolCall']} toolCall, {stats['toolResult']} toolResult",
    ]
    if summary:
        header += ["", f"Summary of the earlier conversation ({source_kind} compaction):", summary]
    header += ["", "Continue from this context and ask clarifying questions only if needed."]
    now = datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
    # OpenCode orders by the time-led ids, so its header takes the first turn's time
    stamp = selected[0]["timestamp"] if args.to == "opencode" and selected else now
    selected.insert(0, {"role": "user", "text": "\n".join(header), "timestamp": stamp, "model": None})

    if args.to == "opencode":
        print(json.dumps(opencode_session(selected, source_kind, args.model)))
    else:
        write_claude(selected)


if __name__ == "__main__":
    main()
