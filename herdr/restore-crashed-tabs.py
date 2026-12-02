#!/usr/bin/env python3
import argparse
import json
import re
import shlex
import sqlite3
import subprocess
import sys
from datetime import UTC, datetime, timedelta
from pathlib import Path

HERDR_DIR = Path.home() / ".config/herdr"
SERVER_LOG = HERDR_DIR / "herdr-server.log"
SNAPSHOT_DIR = HERDR_DIR / "session-snapshots"
CODEX_DIR = Path.home() / ".codex"
CLAUDE_PROJECTS = Path.home() / ".claude/projects"
BURST_WINDOW = timedelta(seconds=10)
BURST_MIN_EXITS = 3

TS_RE = re.compile(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d+)Z")
SNAPSHOT_RE = re.compile(r"^session-0*(\d+)-\d+-\d+\.json$")


def log_time(line):
    m = TS_RE.match(line)
    return datetime.fromisoformat(m.group(1)[:26]) if m else None


def find_crash_start():
    exits, all_exits, shutdowns = [], [], []
    previous, clean, crash = None, False, None
    for line in SERVER_LOG.read_text(errors="replace").replace("\0", "\n").splitlines():
        t = log_time(line)
        if t is None:
            continue
        if "api server listening" in line:
            if previous is not None and not clean:
                recent = [e for e in exits if previous - e <= BURST_WINDOW]
                crash = recent[0] if recent else previous
            exits, clean = [], False
        if 'event="pane.exit"' in line:
            exits.append(t)
            all_exits.append(t)
        elif "server shutdown initiated" in line:
            shutdowns.append(t)
        elif 'event="app.shutdown"' in line:
            clean = True
        previous = t
    for shutdown in shutdowns:
        burst = [e for e in all_exits if abs(shutdown - e) <= BURST_WINDOW]
        if len(burst) >= BURST_MIN_EXITS:
            candidate = min(shutdown, burst[0])
            if crash is None or candidate > crash:
                crash = candidate
    return crash


def pick_snapshot(crash):
    best = None
    for f in SNAPSHOT_DIR.iterdir():
        m = SNAPSHOT_RE.match(f.name)
        if not m:
            continue
        taken = datetime.fromtimestamp(int(m.group(1)) / 1e9, UTC).replace(tzinfo=None)
        if taken < crash and (best is None or taken > best[0]):
            best = (taken, f)
    return best


def herdr(*args):
    result = subprocess.run(["herdr", *args], capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or result.stdout.strip())
    out = result.stdout
    return json.loads(out) if out.strip() else {}


def leaves(node):
    if "Pane" in node:
        return [str(node["Pane"])]
    split = node["Split"]
    return leaves(split["first"]) + leaves(split["second"])


def resume_command(pane):
    session = pane.get("agent_session") or {}
    agent, value = session.get("agent"), session.get("value")
    if not value:
        return None
    resume = pane.get("agent_resume") or {}
    if resume.get("agent") == agent and resume.get("source") == session.get("source") and resume.get("argv"):
        return shlex.join(resume["argv"])
    value = shlex.quote(value)
    if agent == "claude":
        return f"claude --resume {value}"
    if agent == "pi":
        return f"pi --session {value}"
    if agent == "codex":
        return f"codex resume {value}"
    if agent == "omp":
        return f"omp --resume {value}"
    if agent == "opencode":
        return f"opencode --session {value}"
    return None


def tab_key(label, cwds):
    return (label or "", tuple(sorted(cwds)))


def session_key(session):
    return session["agent"], session["value"]


def find_live_tab(ws_id, number, tab, live):
    sessions = {session_key(p["agent_session"]) for p in tab["panes"].values() if p.get("agent_session")}
    for pane in live["panes"]:
        if pane.get("agent_session") and session_key(pane["agent_session"]) in sessions:
            return next(t for t in live["tabs"] if t["tab_id"] == pane["tab_id"])
    conflicts = {p["tab_id"] for p in live["panes"] if p.get("agent_session")
                 and any(value == p["agent_session"]["value"] and agent != p["agent_session"]["agent"]
                         for agent, value in sessions)}
    for current in live["tabs"]:
        if current["workspace_id"] == ws_id and current["number"] == number and current["tab_id"] not in conflicts:
            return current
    wanted = tab_key(tab.get("custom_name"), [p.get("cwd") or "" for p in tab["panes"].values()])
    for current in live["tabs"]:
        panes = [p for p in live["panes"] if p["tab_id"] == current["tab_id"]]
        if current["workspace_id"] == ws_id and current["tab_id"] not in conflicts and tab_key(current.get("label"), [p.get("cwd") or "" for p in panes]) == wanted:
            return current
    return None


def live_state():
    live = herdr("api", "snapshot")["result"]["snapshot"]
    for pane in live["panes"]:
        if pane.get("agent") and (pane.get("agent_session") or pane["agent"] != "codex"):
            continue
        info = herdr("pane", "process-info", "--pane", pane["pane_id"])["result"]["process_info"]
        pane["foreground_busy"] = not info.get("shell_pid") or info.get("foreground_process_group_id") != info["shell_pid"]
        for process in info["foreground_processes"]:
            if process.get("name") != "codex":
                continue
            pane["agent"] = "codex"
            argv = process.get("argv")
            if not argv:
                path = Path("/proc") / str(process["pid"]) / "cmdline"
                try:
                    argv = path.read_bytes().decode().split("\0")
                except OSError:
                    continue
            for index, arg in enumerate(argv[:-1]):
                if arg == "resume" and re.fullmatch(r"[0-9a-f-]{36}", argv[index + 1]):
                    pane["agent_session"] = {"agent": "codex", "kind": "id", "value": argv[index + 1]}
    return live


def recover_migrated_sessions(saved):
    state = CODEX_DIR / "state_5.sqlite"
    if not state.is_file():
        return
    db = sqlite3.connect(f"file:{state}?mode=ro", uri=True)
    try:
        for ws in saved["workspaces"]:
            for tab in ws["tabs"]:
                for pane in tab["panes"].values():
                    session = pane.get("agent_session", {})
                    if session.get("agent") != "claude":
                        continue
                    value = session["value"]
                    row = db.execute("SELECT rollout_path, cwd, updated_at FROM threads WHERE id = ? AND source = 'cli'", (value,)).fetchone()
                    if row is None or not Path(row[0]).is_file():
                        continue
                    last_claude = 0
                    for path in CLAUDE_PROJECTS.glob(f"*/{value}.jsonl"):
                        with path.open() as lines:
                            for line in lines:
                                try:
                                    entry = json.loads(line)
                                except json.JSONDecodeError:
                                    continue
                                if entry.get("type") in ("user", "assistant") and entry.get("timestamp"):
                                    timestamp = datetime.fromisoformat(entry["timestamp"].replace("Z", "+00:00")).timestamp()
                                    last_claude = max(last_claude, timestamp)
                    if row[2] > last_claude:
                        pane["agent_session"] = {"source": "herdr:codex", "agent": "codex", "kind": "id", "value": value}
                        if Path(row[1]).is_dir():
                            pane["cwd"] = row[1]
    finally:
        db.close()


def recover_session_metadata(saved, snapshot):
    selected = SNAPSHOT_RE.fullmatch(snapshot.name)
    if not selected:
        return
    history = []
    for path in SNAPSHOT_DIR.glob("*.json"):
        match = SNAPSHOT_RE.fullmatch(path.name)
        if match and int(match.group(1)) < int(selected.group(1)):
            history.append((int(match.group(1)), json.loads(path.read_text())))
    for ws in saved["workspaces"]:
        for number, tab in zip(ws["public_tab_numbers"], ws["tabs"]):
            if any(p.get("agent_session") for p in tab["panes"].values()):
                continue
            for _, old in sorted(history, key=lambda entry: entry[0], reverse=True):
                candidates = [p for w in old["workspaces"] if w["id"] == ws["id"]
                              for n, t in zip(w["public_tab_numbers"], w["tabs"]) if n == number
                              for p in t["panes"].values()
                              if p.get("agent_session")]
                if len(candidates) == 1:
                    targets = [p for p in tab["panes"].values() if p.get("cwd") == candidates[0].get("cwd")]
                    if targets:
                        targets[0]["agent_session"] = candidates[0]["agent_session"]
                        targets[0]["agent_resume"] = candidates[0].get("agent_resume")
                    break


def resolve_workspace(ws, live_workspaces, dry_run):
    label = ws.get("custom_name") or Path(ws["identity_cwd"]).name
    for lw in live_workspaces:
        if lw["workspace_id"] == ws["id"] or lw["label"] == label:
            return lw["workspace_id"], None
    if dry_run:
        return f"<new {label}>", None
    res = herdr("workspace", "create", "--cwd", ws["identity_cwd"], "--label", label, "--no-focus")["result"]
    return res["workspace"]["workspace_id"], res["root_pane"]["pane_id"]


def wait_for_prompt(pane_id):
    # typing before zsh's line editor is up can get swallowed
    herdr("pane", "wait-output", pane_id, "--match", "λ ›", "--timeout", "10000")


def fill_pane(pane_id, pane):
    cmd = resume_command(pane)
    if cmd:
        wait_for_prompt(pane_id)
        info = herdr("pane", "process-info", "--pane", pane_id)["result"]["process_info"]
        if not info.get("shell_pid") or info.get("foreground_process_group_id") != info["shell_pid"]:
            raise RuntimeError(f"pane {pane_id} is not at a shell prompt")
        cwd = pane.get("cwd") or str(Path.home())
        herdr("pane", "run", pane_id, f"cd -- {shlex.quote(cwd)} && {cmd}")
    if pane.get("label"):
        herdr("pane", "rename", pane_id, pane["label"])


def restore_existing_tab(current, tab, live, sessions, dry_run):
    available = [p for p in live["panes"] if p["tab_id"] == current["tab_id"]
                 and not p.get("agent") and not p.get("foreground_busy")]
    assigned = {session_key(p["agent_session"]): p for p in available if p.get("agent_session")}
    saved = [p for p in tab["panes"].values() if p.get("agent_session")]
    saved.sort(key=lambda p: session_key(p["agent_session"]) not in assigned)
    restored = 0
    for pane in saved:
        session = pane["agent_session"]
        if session_key(session) in sessions:
            continue
        matches = [p for p in available if p.get("cwd") == pane.get("cwd")]
        if not matches:
            print(f"  = {describe(tab)} (existing tab occupied or layout changed)")
            continue
        if not resume_command(pane):
            raise RuntimeError(f"cannot resume {session['agent']} in {describe(tab)}")
        target = assigned.get(session_key(session))
        if target not in matches:
            target = matches[0]
        print(f"  + resume {session['agent']} in {target['pane_id']}: {describe(tab)}")
        if not dry_run:
            fill_pane(target["pane_id"], pane)
        available.remove(target)
        sessions.add(session_key(session))
        restored += 1
    return restored


def build(node, pane_id, panes):
    if "Pane" in node:
        fill_pane(pane_id, panes[str(node["Pane"])])
        return
    split = node["Split"]
    # herdr's Vertical stacks top/bottom: saved ratios are fractions of the row count
    direction = "down" if split["direction"] == "Vertical" else "right"
    second_cwd = panes[leaves(split["second"])[0]].get("cwd") or str(Path.home())
    new = herdr("pane", "split", pane_id, "--direction", direction, "--ratio", str(split["ratio"]),
                "--cwd", second_cwd, "--no-focus")["result"]["pane"]["pane_id"]
    build(split["first"], pane_id, panes)
    build(split["second"], new, panes)


def restore_tab(ws_id, tab, reuse_root):
    panes = tab["panes"]
    first_cwd = panes[leaves(tab["layout"])[0]].get("cwd") or str(Path.home())
    if reuse_root:
        root = reuse_root
        if tab.get("custom_name"):
            tab_id = herdr("pane", "get", root)["result"]["pane"]["tab_id"]
            herdr("tab", "rename", tab_id, tab["custom_name"])
    else:
        args = ["tab", "create", "--workspace", ws_id, "--cwd", first_cwd, "--no-focus"]
        if tab.get("custom_name"):
            args += ["--label", tab["custom_name"]]
        root = herdr(*args)["result"]["root_pane"]["pane_id"]
    build(tab["layout"], root, panes)


def describe(tab):
    agents = [resume_command(p) or f"<{p['agent_session'].get('agent')}: not resumable>"
              for p in tab["panes"].values() if p.get("agent_session")]
    return f"{tab.get('custom_name') or '(unnamed)'}" + (f"  [{'; '.join(agents)}]" if agents else "")


def main():
    ap = argparse.ArgumentParser(description="Reopen herdr tabs open before the last crash but not open now")
    ap.add_argument("--dry-run", action="store_true", help="only print what would be reopened")
    ap.add_argument("--snapshot", type=Path, help="restore from this snapshot instead of the pre-crash one")
    args = ap.parse_args()

    if args.snapshot:
        snapshot = args.snapshot
    else:
        crash = find_crash_start()
        if crash is None:
            sys.exit(f"no crash found in {SERVER_LOG}; select a recovery file with --snapshot")
        picked = pick_snapshot(crash)
        if picked is None:
            sys.exit(f"no snapshot in {SNAPSHOT_DIR} predates the crash at {crash:%F %T} UTC")
        snapshot = picked[1]
        print(f"recovery boundary at {crash:%F %T} UTC, using snapshot taken {picked[0]:%F %T} UTC")
        print("  (tabs opened between the two are not recoverable)")

    saved = json.loads(snapshot.read_text())
    recover_session_metadata(saved, snapshot)
    recover_migrated_sessions(saved)
    live = live_state()
    live_sessions = {session_key(p["agent_session"]) for p in live["panes"]
                     if p.get("agent_session") and p.get("agent") == p["agent_session"]["agent"]}
    restored, resumed = 0, 0
    for ws in saved["workspaces"]:
        ws_id, reuse_root = None, None
        print(f"{Path(ws['identity_cwd']).name}:")
        for number, tab in zip(ws["public_tab_numbers"], ws["tabs"]):
            current = find_live_tab(ws["id"], number, tab, live)
            if current:
                resumed += restore_existing_tab(current, tab, live, live_sessions, args.dry_run)
                continue
            for pane in tab["panes"].values():
                if pane.get("agent_session") and not resume_command(pane):
                    sys.exit(f"cannot resume {describe(tab)}")
            if ws_id is None:
                ws_id, reuse_root = resolve_workspace(ws, live["workspaces"], args.dry_run)
            print(f"  + {describe(tab)}")
            if not args.dry_run:
                restore_tab(ws_id, tab, reuse_root)
                reuse_root = None
            live_sessions.update(session_key(p["agent_session"]) for p in tab["panes"].values() if p.get("agent_session"))
            restored += 1
    if not args.dry_run:
        for pane in live_state()["panes"]:
            session = pane.get("agent_session", {})
            if session.get("agent") == "codex" and not session.get("source"):
                herdr("pane", "report-agent-session", pane["pane_id"], "--source", "herdr:codex",
                      "--agent", "codex", "--agent-session-id", session["value"])
    print(f"{'would reopen' if args.dry_run else 'reopened'} {restored} tab(s), "
          f"{'would resume' if args.dry_run else 'resumed'} {resumed} agent(s) in existing tabs")


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as error:
        sys.exit(str(error))
