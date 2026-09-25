#!/usr/bin/env python3
# A mass SIGTERM makes herdr close the dead tabs and save session.json before
# shutting down, so only a pre-crash recovery copy still holds the full layout

import argparse
import json
import re
import subprocess
import sys
from datetime import UTC, datetime, timedelta
from pathlib import Path

HERDR_DIR = Path.home() / ".config/herdr"
SERVER_LOG = HERDR_DIR / "herdr-server.log"
SNAPSHOT_DIR = HERDR_DIR / "session-snapshots"
BURST_WINDOW = timedelta(seconds=10)
BURST_MIN_EXITS = 3

TS_RE = re.compile(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d+)Z")
SNAPSHOT_RE = re.compile(r"^session-0*(\d+)-\d+-\d+\.json$")


def log_time(line):
    m = TS_RE.match(line)
    return datetime.fromisoformat(m.group(1)[:26]) if m else None


def find_crash_start():
    exits, crash = [], None
    for line in SERVER_LOG.read_text(errors="replace").splitlines():
        t = log_time(line)
        if t is None:
            continue
        if 'event="pane.exit"' in line:
            exits.append(t)
        elif "server shutdown initiated" in line:
            burst = [e for e in exits if t - e <= BURST_WINDOW]
            if len(burst) >= BURST_MIN_EXITS:
                crash = burst[0]
            exits = []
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
    out = subprocess.run(["herdr", *args], check=True, capture_output=True, text=True).stdout
    return json.loads(out) if out.strip() else {}


def leaves(node):
    if "Pane" in node:
        return [str(node["Pane"])]
    split = node["Split"]
    return leaves(split["first"]) + leaves(split["second"])


def resume_command(session):
    agent, value = session.get("agent"), session.get("value")
    if agent == "claude":
        return f"claude --resume {value}"
    if agent == "pi":
        return f"pi --session {value}"
    return None


def tab_key(label, cwds):
    return (label or "", tuple(sorted(cwds)))


def live_state():
    snap = herdr("api", "snapshot")["result"]["snapshot"]
    sessions = {p["agent_session"]["value"] for p in snap["panes"] if p.get("agent_session")}
    tab_cwds = {}
    for p in snap["panes"]:
        tab_cwds.setdefault(p["tab_id"], []).append(p.get("cwd") or "")
    tabs = {(t["workspace_id"], *tab_key(t.get("label"), tab_cwds.get(t["tab_id"], [])))
            for t in snap["tabs"]}
    return snap["workspaces"], sessions, tabs


def is_open(ws_id, tab, live_sessions, live_tabs):
    panes = tab["panes"].values()
    sessions = {p["agent_session"]["value"] for p in panes if p.get("agent_session")}
    if sessions:
        return bool(sessions & live_sessions)
    return (ws_id, *tab_key(tab.get("custom_name"), [p.get("cwd") or "" for p in panes])) in live_tabs


def resolve_workspace(ws, live_workspaces, dry_run):
    label = ws.get("label") or Path(ws["identity_cwd"]).name
    for lw in live_workspaces:
        if lw["workspace_id"] == ws["id"] or lw["label"] == label:
            return lw["workspace_id"], None
    if dry_run:
        return f"<new {label}>", None
    res = herdr("workspace", "create", "--cwd", ws["identity_cwd"], "--label", label, "--no-focus")["result"]
    return res["workspace"]["workspace_id"], res["root_pane"]["pane_id"]


def wait_for_prompt(pane_id):
    # typing before zsh's line editor is up can get swallowed
    subprocess.run(["herdr", "pane", "wait-output", pane_id, "--regex", r"\S", "--timeout", "10000"],
                   capture_output=True)


def fill_pane(pane_id, pane):
    if pane.get("label"):
        herdr("pane", "rename", pane_id, pane["label"])
    cmd = resume_command(pane["agent_session"]) if pane.get("agent_session") else None
    if cmd:
        wait_for_prompt(pane_id)
        herdr("pane", "run", pane_id, cmd)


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
    agents = [resume_command(p["agent_session"]) or f"<{p['agent_session'].get('agent')}: not resumable>"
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
            sys.exit(f"no crash found in {SERVER_LOG} (no pane-exit burst before a shutdown)")
        picked = pick_snapshot(crash)
        if picked is None:
            sys.exit(f"no snapshot in {SNAPSHOT_DIR} predates the crash at {crash:%F %T} UTC")
        snapshot = picked[1]
        print(f"crash at {crash:%F %T} UTC, restoring from snapshot taken {picked[0]:%F %T} UTC")
        print("  (tabs opened between the two are not recoverable)")

    saved = json.loads(snapshot.read_text())
    live_workspaces, live_sessions, live_tabs = live_state()
    restored = 0
    for ws in saved["workspaces"]:
        missing = [t for t in ws["tabs"] if not is_open(ws["id"], t, live_sessions, live_tabs)]
        if not missing:
            continue
        ws_id, reuse_root = resolve_workspace(ws, live_workspaces, args.dry_run)
        print(f"{Path(ws['identity_cwd']).name}:")
        for tab in missing:
            print(f"  + {describe(tab)}")
            if not args.dry_run:
                restore_tab(ws_id, tab, reuse_root)
                reuse_root = None
            restored += 1
    print(f"{'would reopen' if args.dry_run else 'reopened'} {restored} tab(s)")


if __name__ == "__main__":
    main()
