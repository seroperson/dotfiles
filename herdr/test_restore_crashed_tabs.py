import importlib.util
import json
import sys
import unittest
from datetime import datetime
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("restore", Path(__file__).with_name("restore-crashed-tabs.py"))
restore = importlib.util.module_from_spec(spec)
spec.loader.exec_module(restore)


class RestoreTests(unittest.TestCase):
    def test_saved_resume_command_keeps_subscription_mode(self):
        pane = {
            "agent_session": {"source": "herdr:claude", "agent": "claude", "value": "session-id"},
            "agent_resume": {"source": "herdr:claude", "agent": "claude",
                             "argv": ["claude", "--codex", "--resume", "session-id"]},
        }
        self.assertEqual(restore.resume_command(pane), "claude --codex --resume session-id")
        pane["agent_session"] = {"source": "herdr:codex", "agent": "codex", "value": "session-id"}
        self.assertEqual(restore.resume_command(pane), "codex resume session-id")

    def test_nul_gap_before_server_restart(self):
        with TemporaryDirectory() as directory:
            log = Path(directory) / "server.log"
            log.write_bytes(b"2026-11-24T02:34:12.000Z session saved\n"
                            b"\x00\x002026-11-24T02:52:44.000Z api server listening\n")
            with patch.object(restore, "SERVER_LOG", log):
                self.assertEqual(restore.find_crash_start(), datetime(2026, 11, 24, 2, 34, 12))

    def test_only_resume_saved_session_at_shell(self):
        panes = [{"cwd": "/work", "agent_session": {"agent": "pi", "value": value}}
                 for value in ["running", "editor", "shell"]]
        tab = {"panes": dict(enumerate(panes))}
        workspace = {"id": "ws", "identity_cwd": "/work", "public_tab_numbers": [1], "tabs": [tab]}
        live = {"tabs": [{"workspace_id": "ws", "number": 1, "tab_id": "tab"}],
                "panes": [dict(p, pane_id=p["agent_session"]["value"], tab_id="tab") for p in panes]}
        live["panes"][0]["agent"] = "pi"

        def api(*args):
            if args == ("api", "snapshot"):
                return {"result": {"snapshot": live}}
            self.assertEqual(args[:3], ("pane", "process-info", "--pane"))
            group = 2 if args[-1] == "editor" else 1
            return {"result": {"process_info": {"shell_pid": 1, "foreground_process_group_id": group,
                                                "foreground_processes": []}}}

        with TemporaryDirectory() as directory:
            snapshot = Path(directory) / "session.json"
            snapshot.write_text(json.dumps({"workspaces": [workspace]}))
            with (patch.object(sys, "argv", ["restore", "--snapshot", str(snapshot)]),
                  patch.object(restore, "CODEX_DIR", Path(directory)),
                  patch.object(restore, "herdr", side_effect=api),
                  patch.object(restore, "fill_pane") as fill):
                restore.main()
            fill.assert_called_once_with("shell", panes[2])


if __name__ == "__main__":
    unittest.main()
