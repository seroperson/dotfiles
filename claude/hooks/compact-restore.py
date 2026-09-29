#!/usr/bin/env python3
import json
import sys
from collections import Counter

EDIT_TOOLS = {"Edit": "file_path", "MultiEdit": "file_path", "Write": "file_path", "NotebookEdit": "notebook_path"}
LAST_PROMPTS = 3
PROMPT_CHARS = 1500


def user_prompt(entry: dict) -> str | None:
    if entry.get("isMeta") or entry.get("isCompactSummary"):
        return None
    content = (entry.get("message") or {}).get("content")
    if isinstance(content, str):
        text = content
    elif isinstance(content, list) and not any(b.get("type") == "tool_result" for b in content):
        text = "\n".join(b.get("text", "") for b in content if b.get("type") == "text")
    else:
        return None
    text = text.strip()
    if not text or text.startswith(("<local-command", "/compact")) or "<command-name>/compact" in text:
        return None
    return text


def scan(transcript_path: str):
    boundaries, edits, prompts = [], [], []
    with open(transcript_path, encoding="utf-8", errors="replace") as f:
        for lineno, line in enumerate(f, 1):
            # substring prefilter keeps 100MB+ transcripts within the hook timeout
            is_boundary = '"compact_boundary"' in line
            if not is_boundary and '"type":"user"' not in line and '"tool_use"' not in line:
                continue
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if is_boundary and entry.get("subtype") == "compact_boundary":
                boundaries.append(lineno)
            elif entry.get("type") == "user":
                if text := user_prompt(entry):
                    prompts.append((lineno, text))
            elif entry.get("type") == "assistant":
                for block in (entry.get("message") or {}).get("content") or []:
                    key = EDIT_TOOLS.get(block.get("name")) if block.get("type") == "tool_use" else None
                    if key and (path := (block.get("input") or {}).get(key)):
                        edits.append((lineno, path))
    return boundaries, edits, prompts


def main():
    try:
        transcript_path = json.load(sys.stdin)["transcript_path"]
        boundaries, edits, prompts = scan(transcript_path)
    except (OSError, ValueError, KeyError, TypeError):
        return
    if not boundaries:
        return
    start = boundaries[-2] if len(boundaries) > 1 else 0
    end = boundaries[-1]
    in_segment = lambda item: start < item[0] < end
    edited = Counter(path for _, path in filter(in_segment, edits))
    recent = [text for _, text in filter(in_segment, prompts)][-LAST_PROMPTS:]

    lines = [
        "Exact facts from before this compaction, extracted from the transcript (the summary above may paraphrase them).",
        f"Full pre-compaction history: {transcript_path} lines {start + 1}-{end - 1} (JSONL) - grep it for exact "
        "errors, commands or file contents instead of guessing or re-running.",
    ]
    if edited:
        lines.append("\nFiles edited (edit count):")
        lines += [f"- {path} ({n})" for path, n in edited.most_common()]
    if recent:
        lines.append("\nLast user messages, verbatim:")
        lines += [f"<user_message>\n{text[:PROMPT_CHARS]}\n</user_message>" for text in recent]
    print(json.dumps({
        "hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": "\n".join(lines)}
    }))


if __name__ == "__main__":
    main()
