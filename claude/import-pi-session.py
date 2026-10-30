import argparse
import json
import os
import re
import sys
import uuid
from datetime import datetime, timezone
from pathlib import Path

PI_SESSIONS = Path.home() / ".pi" / "agent" / "sessions"
OMP_SESSIONS = Path.home() / ".omp" / "agent" / "sessions"
CLAUDE_PROJECTS = Path.home() / ".claude" / "projects"
TRUNCATE = 4000


def fail(message):
    sys.exit(f"claudexpr: {message}")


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
    return "\n".join(b.get("text", "") for b in content or [] if b.get("type") == "text")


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


def main():
    parser = argparse.ArgumentParser(prog="claudecr")
    parser.add_argument("session", help="pi session id, id prefix or .jsonl path")
    parser.add_argument("--mode", choices=["compact", "strict"], default="compact")
    parser.add_argument("--turns", type=int, default=60)
    args = parser.parse_args()

    source = resolve(args.session)
    branch, summary = active_path(source)
    turns, stats = parse(branch, args.mode == "strict")
    if not turns and not summary:
        fail(f"no importable turns in {source}")
    selected = turns[-min(max(args.turns, 1), 400) :]

    header = [
        f"Imported from pi session: {source}",
        f"Import mode: {args.mode}",
        f"Imported turns: {len(selected)} (total parsed: {len(turns)})",
        f"Observed tool activity in source: {stats['toolCall']} toolCall, {stats['toolResult']} toolResult",
    ]
    if summary:
        header += ["", "Summary of the earlier conversation (pi compaction):", summary]
    header += ["", "Continue from this context and ask clarifying questions only if needed."]
    now = datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
    selected.insert(0, {"role": "user", "text": "\n".join(header), "timestamp": now, "model": None})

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


if __name__ == "__main__":
    main()
