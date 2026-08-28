#!/bin/sh
# herdr integration for zcode.
#
# `herdr integration list` has no zcode entry, so this hand-rolls the state
# half against the same socket RPC pi's managed extension uses
# (pi/extensions/herdr-agent-state.ts): pane.report_agent, which claims the
# pane for the agent and drives the sidebar's working/idle icon. Wired to
# SessionStart / UserPromptSubmit / Stop in zcode/config.json; zcode emits
# Claude-Code-shaped hook payloads, so the field names match claude's.
#
# No pane.report_agent_session: herdr answers it with ok and then drops the
# reference for an agent it cannot resume, so it buys nothing until herdr
# ships a zcode integration of its own.
#
# Naming is the other half. herdr's usual source is the pane's terminal title,
# but zcode never sets one (no OSC 0/2 anywhere in its runtime), so the pane
# would stay on the shell's own title. The first prompt of a session names it
# instead, the way pi's herdr-tab-name.ts does.
#
# Self-check: sh herdr.sh --test

set -eu

if [ "${1:-}" = "--test" ]; then
  fail=0
  dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT HUP INT TERM
  # stands in for the rename hook and records the title it was handed
  printf '#!/bin/sh\nprintf "%%s" "$1" >"%s/renamed"\n' "$dir" >"$dir/stub"
  chmod +x "$dir/stub"
  run() { # payload -> the title passed to the rename hook, if any
    rm -f "$dir/renamed"
    printf '%s' "$1" | HERDR_ENV=1 HERDR_PANE_ID=test HERDR_SOCKET_PATH=/nonexistent \
      HERDR_ZCODE_MARKER_DIR="$dir" HERDR_TAB_NAME_HOOK="$dir/stub" sh "$0" >/dev/null 2>&1 || true
    cat "$dir/renamed" 2>/dev/null || true
  }
  check() { # name, payload, expected-title
    got=$(run "$2")
    if [ "$got" = "$3" ]; then echo "  ok   $1"
    else echo "  FAIL $1 (expected '$3', got '$got')"; fail=1; fi
  }
  check "prompt names the session" \
    '{"hook_event_name":"UserPromptSubmit","session_id":"s1","prompt":"Fix the flaky test"}' \
    "Fix the flaky test"
  check "first line only, collapsed" \
    '{"hook_event_name":"UserPromptSubmit","session_id":"s2","prompt":"  ## Add   retries\nand a test\n"}' \
    "Add retries"
  check "renames once per session" \
    '{"hook_event_name":"UserPromptSubmit","session_id":"s1","prompt":"a follow-up"}' ""
  check "no rename without a session" \
    '{"hook_event_name":"UserPromptSubmit","prompt":"hi"}' ""
  check "subagent turns ignored" \
    '{"hook_event_name":"UserPromptSubmit","session_id":"s3","prompt":"hi","agent_type":"general-purpose"}' ""
  check "stop never renames" \
    '{"hook_event_name":"Stop","session_id":"s4","last_assistant_message":"done"}' ""
  exit $fail
fi

# --claim / --release carry no payload: the zcode shell function in
# zsh/alias.zsh calls them around the TUI, because zcode emits no hook at all
# until the first prompt is submitted - SessionStart included - so nothing
# inside zcode can put the pane in the agents list when it opens
if [ "${1:-}" = "--claim" ] || [ "${1:-}" = "--release" ]; then
  [ "${HERDR_ENV:-}" = "1" ] || exit 0
  [ -n "${HERDR_SOCKET_PATH:-}" ] || exit 0
  [ -n "${HERDR_PANE_ID:-}" ] || exit 0
  command -v python3 >/dev/null 2>&1 || exit 0
  HERDR_ZCODE_MODE="$1" python3 - <<'PY'
import json, os, socket, time

params = {
    "pane_id": os.environ["HERDR_PANE_ID"],
    "source": "herdr:zcode",
    "agent": "zcode",
    "seq": time.time_ns(),
}
if os.environ["HERDR_ZCODE_MODE"] == "--claim":
    method = "pane.report_agent"
    params["state"] = "idle"
else:
    method = "pane.release_agent"
try:
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.settimeout(0.5)
    client.connect(os.environ["HERDR_SOCKET_PATH"])
    client.sendall(
        (json.dumps({"id": "herdr:zcode:mode", "method": method, "params": params}) + "\n").encode()
    )
    try:
        client.recv(4096)
    except Exception:
        pass
    client.close()
except Exception:
    pass
PY
  exit 0
fi

# --quota fills the sidebar's $zcode_limit with the plan windows spent. zcode's own
# footer cannot show them: it is a hardcoded field list in updateMetadata()
# inside the vendored @zcode/tui bundle, with no config or plugin seam, and an
# npm update would overwrite any patch. usagebar publishes $limit for the
# agents it compiles in, so zcode publishes its own the same way it does
# $context. Fetched at most once a minute and shared by every pane
if [ "${1:-}" = "--quota" ]; then
  [ "${HERDR_ENV:-}" = "1" ] || exit 0
  [ -n "${HERDR_SOCKET_PATH:-}" ] || exit 0
  [ -n "${HERDR_PANE_ID:-}" ] || exit 0
  [ -n "${ZAI_API_KEY:-}" ] || exit 0
  command -v python3 >/dev/null 2>&1 || exit 0
  python3 - <<'PY'
import json, os, socket, time, urllib.request

URL = "https://api.z.ai/api/monitor/usage/quota/limit"
# unit 3 is the rolling 5h window and unit 6 the weekly one, both reported as
# CREDIT_LIMIT with `usage` the allowance and `currentValue` what is spent;
# unit 5 is the monthly web-search quota and is deliberately left out
WINDOWS = {3: "5h", 6: "7d"}
TTL = 60
cache = os.path.join(
    os.environ.get("XDG_RUNTIME_DIR") or "/tmp", "herdr-zcode-quota.json"
)


def limits():
    try:
        if time.time() - os.path.getmtime(cache) < TTL:
            with open(cache, encoding="utf-8") as handle:
                return json.load(handle)
    except (OSError, ValueError):
        pass
    request = urllib.request.Request(
        URL, headers={"Authorization": f"Bearer {os.environ['ZAI_API_KEY']}"}
    )
    with urllib.request.urlopen(request, timeout=3) as response:
        body = json.load(response)
    found = (body.get("data") or {}).get("limits") or []
    tmp = f"{cache}.{os.getpid()}"
    with open(os.open(tmp, os.O_CREAT | os.O_WRONLY, 0o600), "w", encoding="utf-8") as handle:
        json.dump(found, handle)
    os.replace(tmp, cache)  # atomic, so a concurrent reader never sees a partial file
    return found


def used(limit):
    """Percent of the window spent, the way claude's statusline and pi's footer
    both read it - low is good. `percentage` already holds this but is rounded
    to whole points, so prefer the raw credits when both are present."""
    total, spent = limit.get("usage"), limit.get("currentValue")
    if isinstance(total, (int, float)) and total and isinstance(spent, (int, float)):
        return round(100 * spent / total)
    share = limit.get("percentage")
    return round(share) if isinstance(share, (int, float)) else None


try:
    parts = []
    for limit in sorted(limits(), key=lambda item: item.get("unit", 0)):
        label = WINDOWS.get(limit.get("unit"))
        value = used(limit) if label else None
        if value is not None:
            parts.append(f"{label}: {value}%")
    if not parts:
        raise SystemExit(0)
    request = {
        "id": "herdr:zcode:quota",
        "method": "pane.report_metadata",
        "params": {
            "pane_id": os.environ["HERDR_PANE_ID"],
            "source": "herdr:zcode",
            "seq": time.time_ns(),
            # not "limit": usagebar owns that key for claude and pi, and the
            # sidebar row would then show the column on their rows too
            "tokens": {"zcode_limit": " · ".join(parts)},
        },
    }
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.settimeout(0.5)
    client.connect(os.environ["HERDR_SOCKET_PATH"])
    client.sendall((json.dumps(request) + "\n").encode())
    try:
        client.recv(4096)
    except Exception:
        pass
    client.close()
except Exception:
    pass
PY
  exit 0
fi

# via a file, not a pipe: the python below arrives on stdin as a heredoc, so
# stdin is already spoken for by the time it runs
payload_file=$(mktemp "${TMPDIR:-/tmp}/herdr-zcode-hook.XXXXXX") || exit 0
trap 'rm -f "$payload_file"' EXIT HUP INT TERM
cat >"$payload_file" 2>/dev/null || true

[ "${HERDR_ENV:-}" = "1" ] || exit 0
[ -n "${HERDR_SOCKET_PATH:-}" ] || exit 0
[ -n "${HERDR_PANE_ID:-}" ] || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

# The label, when this prompt is the one that names the session; empty
# otherwise. Never reaches zcode: it only parses hook stdout starting with '{'
label=$(HERDR_ZCODE_PAYLOAD_FILE="$payload_file" python3 - <<'PY'
import json, os, random, socket, sqlite3, time

source = "herdr:zcode"

# glm-5.2 is absent from zcode's bundled catalog, so it has no entry here and
# falls back to a bare token count rather than a made-up percentage
CONTEXT_LIMITS = {"glm-5.3-flash": 1000000, "glm-5.3": 1000000, "glm-4.7": 204800, "glm-5-turbo": 200000}

try:
    with open(os.environ["HERDR_ZCODE_PAYLOAD_FILE"], encoding="utf-8") as handle:
        payload = json.loads(handle.read() or "{}")
except (OSError, ValueError):
    raise SystemExit(0)

# subagent turns carry agent_type; only the root session owns the pane's state
if payload.get("agent_type"):
    raise SystemExit(0)

event = payload.get("hook_event_name") or ""
session_id = payload.get("session_id") or None
pane_id = os.environ["HERDR_PANE_ID"]
socket_path = os.environ["HERDR_SOCKET_PATH"]

seq = time.time_ns()


def send_raw(method, extra):
    """Each method takes only the fields its own schema declares; pane_id,
    source and the shared seq are common to all of them."""
    global seq
    seq += 1
    request = {
        "id": f"{source}:{int(time.time() * 1000)}:{random.randrange(1_000_000):06d}",
        "method": method,
        "params": {"pane_id": pane_id, "source": source, "seq": seq, **extra},
    }
    try:
        client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        client.settimeout(0.5)
        client.connect(socket_path)
        client.sendall((json.dumps(request) + "\n").encode())
        try:
            client.recv(4096)
        except Exception:
            pass
        client.close()
    except Exception:
        pass


def report_context():
    """Fill the sidebar's $context token, which usagebar cannot: its providers
    are compiled in (claude, codex, grok, omp, opencode) and a reinstall wipes
    any local patch, so zcode publishes the same pane metadata itself.

    The last main_turn request's input_tokens is the prompt the model actually
    saw, i.e. the context in use. query_source matters: a turn also fires a
    session_title call of a few hundred tokens and any subagent logs its own
    child context, so the plain newest row reads as ~0. turn_usage is no good
    either, it sums every request in the turn."""
    if not session_id:
        return
    db = os.path.expanduser("~/.zcode/cli/db/db.sqlite")
    try:
        con = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=0.5)
        try:
            row = con.execute(
                "select model_id, input_tokens from model_usage"
                " where session_id = ? and query_source = 'main_turn'"
                " order by started_at desc limit 1",
                (session_id,),
            ).fetchone()
        finally:
            con.close()
    except sqlite3.Error:
        return
    if not row or not row[1]:
        return
    model, used = row[0], int(row[1])
    limit = CONTEXT_LIMITS.get(model)
    text = f"⛁ {used // 1000}k"
    if limit:
        text = f"⛁ {round(used * 100 / limit)}% ({used // 1000}k)"
    send_raw("pane.report_metadata", {"tokens": {"context": text, "provider": "zai"}})


def label_once():
    """First prompt of a session names it; later ones describe follow-ups."""
    if not session_id:
        return
    marker_dir = os.environ.get("HERDR_ZCODE_MARKER_DIR") or os.environ.get(
        "XDG_RUNTIME_DIR"
    ) or "/tmp"
    marker = os.path.join(marker_dir, f"herdr-zcode-{session_id}.named")
    try:
        # O_EXCL so two prompts racing cannot both claim the name
        os.close(os.open(marker, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
    except OSError:
        return
    text = (payload.get("prompt") or "").split("\n")[0]
    text = " ".join(text.split()).lstrip("#*->/ ").strip()
    if text:
        print(text[:60])


def send_state(state):
    send_raw("pane.report_agent", {"agent": "zcode", "state": state})


if event == "SessionStart":
    # arrives with the first prompt, not at TUI startup, so the pane is
    # already claimed by then (--claim); harmless, and it is the only claim
    # for a headless `zcode --prompt` run, which never goes through the
    # shell function
    send_state("idle")
elif event == "UserPromptSubmit":
    send_state("working")
    label_once()
elif event == "Stop":
    send_state("idle")
    # after the turn, so the row shows the context the last request carried
    report_context()
PY
) || exit 0

# Shared with Claude Code's hook: the tab-vs-pane claim rule lives there, this
# only supplies the title Claude gets from its terminal title for free
[ -n "$label" ] && sh "${HERDR_TAB_NAME_HOOK:-$HOME/.claude/hooks/herdr-tab-name.sh}" "$label" >/dev/null 2>&1

# Detached, so a slow or hanging quota request never holds up the turn. Every
# event refreshes it; the 60s cache keeps that to one request a minute
[ -z "${HERDR_TAB_NAME_HOOK:-}" ] &&
  (setsid sh "$0" --quota >/dev/null 2>&1 &) 2>/dev/null
exit 0
