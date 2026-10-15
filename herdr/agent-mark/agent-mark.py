#!/usr/bin/env python3
import fcntl
import json
import os
import subprocess
import sys

COLORS = ["red", "peach", "yellow", "green", "blue", "mauve"]
HERDR = os.environ.get("HERDR_BIN_PATH", "herdr")
STATE_DIR = os.environ["HERDR_PLUGIN_STATE_DIR"]
STATE_FILE = os.path.join(STATE_DIR, "marks.json")


def herdr(*args, check=True):
    out = subprocess.run([HERDR, *args], capture_output=True, text=True)
    if out.returncode:
        if not check:
            return None
        sys.exit(out.stderr.strip() or out.returncode)
    return json.loads(out.stdout)["result"] if out.stdout else None


def load():
    try:
        with open(STATE_FILE) as f:
            return json.load(f)
    except (FileNotFoundError, ValueError):
        return {}


def save(state):
    tmp = STATE_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(state, f)
    os.replace(tmp, STATE_FILE)


def session_key(pane):
    session = pane.get("agent_session")
    return f"{session['agent']}:{session['value']}" if session else None


def live_mark(pane):
    tokens = pane.get("tokens") or {}
    return next((c for c in COLORS if f"mark_{c}" in tokens), None)


# one token per color: reporters cannot send colors, the sidebar cell fixes fg
def apply(pane_id, color):
    args = ["pane", "report-metadata", pane_id, "--source", "agent-mark"]
    for c in COLORS:
        args += ["--token", f"mark_{c}=●"] if c == color else ["--clear-token", f"mark_{c}"]
    herdr(*args)


def mark(pane, color):
    key = session_key(pane)
    if key:
        state = load()
        if color:
            state[key] = color
        else:
            state.pop(key, None)
        save(state)
    apply(pane["pane_id"], color)


def restore(pane):
    key = session_key(pane)
    if not key:
        return
    state = load()
    saved, live = state.get(key), live_mark(pane)
    if saved and saved != live:
        apply(pane["pane_id"], saved)
    elif live and not saved:
        state[key] = live
        save(state)


def current_pane():
    return herdr("pane", "get", os.environ["HERDR_PANE_ID"])["pane"]


def run(cmd, args):
    if cmd == "cycle":
        pane = current_pane()
        live = live_mark(pane)
        step = COLORS.index(live) + 1 if live else 0
        mark(pane, COLORS[step] if step < len(COLORS) else None)
    elif cmd == "set" and args and args[0] in COLORS:
        mark(current_pane(), args[0])
    elif cmd == "clear":
        mark(current_pane(), None)
    elif cmd == "restore":
        # an agent exiting with its pane fires this after the pane is gone
        pane = herdr("pane", "get", os.environ["HERDR_PANE_ID"], check=False)
        if pane:
            restore(pane["pane"])
    elif cmd == "restore-all":
        for pane in herdr("api", "snapshot")["snapshot"]["panes"]:
            restore(pane)
    else:
        sys.exit("usage: agent-mark.py cycle|set <color>|clear|restore|restore-all")


os.makedirs(STATE_DIR, exist_ok=True)
with open(STATE_FILE + ".lock", "w") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    run(sys.argv[1] if len(sys.argv) > 1 else "", sys.argv[2:])
