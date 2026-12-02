from contextlib import closing
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import socket
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


HOOKS = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("herdr_codex", HOOKS / "herdr-codex.py")
codex = importlib.util.module_from_spec(spec)
spec.loader.exec_module(codex)
FIRST = "11111111-1111-1111-1111-111111111111"
SECOND = "22222222-2222-2222-2222-222222222222"


class ClaudeResumeTests(unittest.TestCase):
    def test_codex_mode_is_preserved_in_herdr_resume_command(self):
        with tempfile.TemporaryDirectory() as directory, socket.socket(socket.AF_UNIX) as server:
            sock = str(Path(directory) / "herdr.sock")
            server.bind(sock)
            server.listen()
            server.settimeout(5)
            env = os.environ | {"HERDR_ENV": "1", "HERDR_PANE_ID": "pane-1", "HERDR_SOCKET_PATH": sock}
            env.pop("CURSOR_VERSION", None)
            payload = json.dumps({"hook_event_name": "SessionStart", "session_id": FIRST, "source": "resume"})
            for provider, expected in (("codex", ["claude", "--codex", "--resume", FIRST]), ("", None)):
                with self.subTest(provider=provider), subprocess.Popen(
                    ["sh", str(HOOKS / "herdr-agent-state.sh"), "session"],
                    stdin=subprocess.PIPE, text=True, env=env | {"CLAUDE_CODE_USAGE_PROVIDER": provider},
                ) as hook:
                    hook.stdin.write(payload)
                    hook.stdin.close()
                    connection, _ = server.accept()
                    with connection, connection.makefile() as reader:
                        request = json.loads(reader.readline())
                        self.assertEqual(request["method"], "pane.report_agent_session")
                        self.assertGreater(request["params"]["seq"], 0)
                        self.assertEqual(request["params"].get("resume_argv"), expected)
                    self.assertEqual(hook.wait(timeout=5), 0)


class SessionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.proc = self.root / "proc"
        self.proc.mkdir()

    def process(self, pid, pane, sessions, args=None):
        process = self.proc / str(pid)
        process.mkdir()
        (process / "cmdline").write_bytes(b"\0".join(os.fsencode(arg) for arg in (args or ["codex", "--no-daemon"])) + b"\0")
        env = {"HERDR_ENV": "1", "HERDR_PANE_ID": pane, "HERDR_SOCKET_PATH": "/fixture.sock", "CODEX_HOME": str(self.root)}
        (process / "environ").write_bytes(b"\0".join(os.fsencode(key + "=" + value) for key, value in env.items()))
        (process / "fd").mkdir()
        for index, (session, source) in enumerate(sessions):
            rollout = self.root / f"rollout-test-{session}.jsonl"
            rollout.write_text(json.dumps({"type": "session_meta", "payload": {"id": session, "source": source}}) + "\n")
            (process / "fd" / str(index)).symlink_to(rollout)

    def test_sessions_in_same_directory_have_distinct_owners(self):
        self.process(1, "pane-a", [(FIRST, "vscode")])
        self.process(2, "pane-b", [(SECOND, "cli")])
        found = codex.owned_sessions(self.proc)
        self.assertEqual({(row[0], row[2]) for row in found}, {("pane-a", FIRST), ("pane-b", SECOND)})

    def test_shared_daemon_never_claims_its_inherited_pane(self):
        self.process(1, "wrong-pane", [(FIRST, "vscode")], ["/bin/codex", "app-server", "--managed-daemon"])
        self.assertEqual(codex.owned_sessions(self.proc), [])

    def test_fork_and_new_use_open_rollout_instead_of_original_argv(self):
        for command in ("fork", "resume"):
            with self.subTest(command=command):
                self.process(1, "pane-a", [(SECOND, "vscode")], ["codex", command, FIRST])
                self.assertEqual(codex.owned_sessions(self.proc)[0][2], SECOND)
                shutil.rmtree(self.proc / "1")

    def test_subagent_rollouts_do_not_replace_root_identity(self):
        self.process(1, "pane-a", [(FIRST, "vscode"), (SECOND, {"subagent": {"thread_spawn": {"parent_thread_id": FIRST}}})])
        self.assertEqual(codex.owned_sessions(self.proc)[0][2], FIRST)

    def test_multiple_roots_and_multiple_processes_in_one_pane_are_ambiguous(self):
        self.process(1, "pane-a", [(FIRST, "cli"), (SECOND, "cli")])
        self.assertEqual(codex.owned_sessions(self.proc), [])
        self.assertEqual(codex.owned_sessions(self.proc, session=SECOND)[0][2], SECOND)
        self.process(2, "pane-b", [(FIRST, "cli")])
        self.process(3, "pane-b", [(SECOND, "cli")])
        self.assertEqual(codex.owned_sessions(self.proc), [])

    def test_missing_rollout_and_dead_process_are_ignored(self):
        self.process(1, "pane-a", [])
        (self.proc / "2").mkdir()
        self.assertEqual(codex.owned_sessions(self.proc), [])

    def test_payload_routes_to_owner_even_with_stale_hook_environment(self):
        entries = [("pane-b", "/other.sock", SECOND, self.root)]
        with patch.object(codex, "owned_sessions", return_value=entries), patch.object(codex, "report") as report, patch.object(sys, "argv", ["hook", "session"]), patch.object(sys, "stdin", io.StringIO(json.dumps({"session_id": SECOND}))), patch.dict(os.environ, {"HERDR_PANE_ID": "wrong-pane"}):
            codex.main()
        report.assert_called_once_with("pane-b", "/other.sock", SECOND)

    def test_unknown_session_does_not_fall_back_to_inherited_pane(self):
        with patch.object(codex, "owned_sessions", return_value=[]), patch.object(codex, "report") as report, patch.object(sys, "argv", ["hook", "session"]), patch.object(sys, "stdin", io.StringIO(json.dumps({"session_id": SECOND}))):
            codex.main()
        report.assert_not_called()

    def test_names_are_read_only_and_bound_as_sql_parameters(self):
        state = self.root / "state_5.sqlite"
        with closing(sqlite3.connect(state)) as db:
            db.execute("CREATE TABLE threads (id TEXT, name TEXT)")
            db.execute("INSERT INTO threads VALUES (?, ?)", (FIRST, "Owner's name"))
            db.commit()
        self.assertEqual(codex.session_name(FIRST, self.root), "Owner's name")
        self.assertEqual(codex.session_name("' OR 1=1 --", self.root), "")
        missing = self.root / "missing"
        missing.mkdir()
        self.assertEqual(codex.session_name(FIRST, missing), "")
        self.assertFalse((missing / "state_5.sqlite").exists())

    def test_unchanged_mapping_is_not_reported_again(self):
        result = subprocess.CompletedProcess([], 0, json.dumps({"result": {"pane": {"agent": "codex", "agent_session": {"agent": "codex", "value": FIRST}}}}))
        with patch.object(codex.subprocess, "run", return_value=result) as run:
            codex.report("pane-a", "/fixture.sock", FIRST)
        self.assertEqual(run.call_count, 1)

    def test_launcher_isolates_only_herdr_sessions_and_preserves_arguments(self):
        binary = self.root / ".nix-profile/bin/codex"
        binary.parent.mkdir(parents=True)
        binary.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\n')
        binary.chmod(0o755)
        for herdr, prefix in (("1", ["--no-daemon"]), ("", [])):
            with self.subTest(herdr=herdr):
                result = subprocess.run(["zsh", str(HOOKS.parents[1] / "codex/codex"), "resume", "session with spaces"], capture_output=True, text=True, env={**os.environ, "HOME": str(self.root), "ZDOTDIR": str(self.root), "HERDR_ENV": herdr}, timeout=5)
                self.assertEqual((result.returncode, result.stderr), (0, ""))
                self.assertEqual(result.stdout.splitlines(), prefix + ["resume", "session with spaces"])

    def test_opencode_launcher_isolates_tui_servers_and_keeps_the_key_from_zen(self):
        binary = self.root / ".nix-profile/bin/opencode2"
        binary.parent.mkdir(parents=True)
        binary.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\nprintf "zen=%s go=%s\\n" "${OPENCODE_API_KEY:-}" "${OPENCODE_GO_KEY:-}"\n')
        binary.chmod(0o755)
        cases = (
            ([], ["--standalone"]),
            (["-s", "ses with spaces"], ["--standalone", "-s", "ses with spaces"]),
            (["session", "list"], ["session", "list"]),
            (["--server=http://x"], ["--server=http://x"]),
        )
        for args, expected in cases:
            with self.subTest(args=args):
                result = subprocess.run(["zsh", str(HOOKS.parents[1] / "opencode/opencode"), *args], capture_output=True, text=True, env={**os.environ, "HOME": str(self.root), "ZDOTDIR": str(self.root), "OPENCODE_API_KEY": "k"}, timeout=5)
                self.assertEqual((result.returncode, result.stderr), (0, ""))
                self.assertEqual(result.stdout.splitlines(), expected + ["zen= go=k"])


class LabelTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.state = self.root / "state.json"
        self.log = self.root / "calls.jsonl"
        self.transcript = self.root / "session.jsonl"
        self.transcript.write_text(json.dumps({"timestamp": "today", "type": "session_info", "name": "New label"}) + "\n")
        self.pane = {"pane_id": "pane-a", "agent": "pi", "agent_session": {"value": str(self.transcript)}, "tab_id": "tab-a", "title": "Old label"}
        stub = self.root / "herdr"
        shutil.copyfile(HOOKS / "herdr-test-fixture.py", stub)
        stub.chmod(0o755)
        self.env = {**os.environ, "HOME": str(self.root), "PATH": str(self.root) + os.pathsep + os.environ["PATH"], "HERDR_ENV": "1", "HERDR_SOCKET_PATH": "/fixture.sock", "HERDR_PANE_ID": "pane-a", "FIXTURE_ROOT": str(self.root)}

    def fire(self, mode="--all", payload=None, label="Manual tab"):
        self.state.write_text(json.dumps({"pane": self.pane, "label": label}))
        result = subprocess.run(["sh", str(HOOKS / "herdr-tab-name.sh"), *([mode] if mode else [])], input=json.dumps(payload or {}), text=True, capture_output=True, env=self.env, timeout=10)
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def test_timestamp_first_transcript_record_names_an_unnamed_pane(self):
        self.pane.pop("title")
        calls = self.fire()
        reports = [call for call in calls if call[:2] == ["pane", "report-metadata"]]
        self.assertEqual(reports[0][-1], "New label")

    def test_matching_label_is_not_reported_and_manual_tab_is_preserved(self):
        self.pane["title"] = "New label"
        calls = self.fire()
        self.assertFalse(any(call[:2] in (["pane", "report-metadata"], ["tab", "rename"]) for call in calls))

    def test_agents_with_in_process_labels_keep_their_published_title(self):
        self.pane["agent"] = "zcode"
        self.pane["terminal_title_stripped"] = "Shell title"
        calls = self.fire()
        self.assertFalse(any(call[:2] == ["pane", "report-metadata"] for call in calls))

    def test_opencode_session_title_drops_its_prefix_and_the_default_title_is_ignored(self):
        self.pane["agent"] = "opencode"
        self.pane["agent_session"] = {"value": "ses_a"}
        for terminal, expected in (("OC | Fix login flow", "Fix login flow"), ("OpenCode", None)):
            with self.subTest(terminal=terminal):
                self.log.unlink(missing_ok=True)
                self.pane["terminal_title_stripped"] = terminal
                reports = [call[-1] for call in self.fire() if call[:2] == ["pane", "report-metadata"]]
                self.assertEqual(reports, [expected] if expected else [])

    def test_matching_pane_label_still_names_default_tab(self):
        self.pane["title"] = "New label"
        self.assertIn(["tab", "rename", "tab-a", "New label"], self.fire(label="3"))

    def test_stale_hook_cannot_name_a_different_session(self):
        calls = self.fire(mode="", payload={"session_id": "different", "transcript_path": str(self.transcript)})
        self.assertEqual(calls, [["pane", "get", "pane-a"]])

    def test_sweep_preserves_embedded_newlines_in_title(self):
        self.transcript.write_text(json.dumps({"type": "session_info", "name": "First\nSecond"}) + "\n")
        calls = self.fire()
        self.assertTrue(any(call[-1] == "First\nSecond" for call in calls))

    def test_no_socket_never_contacts_herdr_in_any_mode(self):
        self.env["HERDR_SOCKET_PATH"] = ""
        for mode in ("", "--all"):
            self.assertEqual(self.fire(mode=mode), [])


if __name__ == "__main__":
    unittest.main()
