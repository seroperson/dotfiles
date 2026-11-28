from contextlib import closing
import argparse
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import re
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch


HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import submission
WAIT_RECEIPT = submission.wait_receipt

loader = importlib.machinery.SourceFileLoader("herd_under_test", str(HERE / "herd"))
spec = importlib.util.spec_from_loader(loader.name, loader)
herd = importlib.util.module_from_spec(spec)
loader.exec_module(herd)


class Transport:
    def __init__(self, root):
        self.path = root / "rollout.jsonl"
        self.path.write_text("")
        self.agent = {"agent": "codex", "agent_session": {"agent": "codex", "kind": "id", "value": "session-a"},
                      "agent_status": "idle", "pane_id": "pane-a", "terminal_id": "term-a", "focused": False,
                      "revision": 2, "state_change_seq": 5}
        self.mode = "submitted"
        self.draft = ""
        self.prompts = []
        self.keys = []
        self.starts = []
        self.swap_session = False
        self.release_polls = None
        with closing(sqlite3.connect(root / "state_5.sqlite")) as db:
            db.execute("CREATE TABLE threads (id TEXT, rollout_path TEXT)")
            db.execute("INSERT INTO threads VALUES (?, ?)", ("session-a", str(self.path)))
            db.commit()
        with closing(sqlite3.connect(root / "queue_1.sqlite")) as db:
            db.execute("CREATE TABLE queued_items (id TEXT, thread_id TEXT, payload_json TEXT)")

    def append(self, text):
        with self.path.open("a") as stream:
            stream.write(json.dumps({"type": "event_msg", "payload": {"type": "item_completed", "item": {"type": "UserMessage", "content": [{"type": "text", "text": text}]}}}) + "\n")

    def __call__(self, *args, parse=True, timeout=None):
        if args[:2] == ("agent", "list"):
            return {"agents": [dict(self.agent)]}
        if args[:2] == ("agent", "get"):
            if self.release_polls is not None:
                if self.release_polls > 0:
                    self.release_polls -= 1
                else:
                    raise herd.HerdrError("agent_not_found", "agent_not_found: pane released")
            return {"agent": dict(self.agent)}
        if args[:2] == ("agent", "start"):
            if self.release_polls is None or self.release_polls > 0:
                raise herd.HerdrError("agent_name_taken", "agent name taken: herdr still lists the agent")
            self.starts.append(args)
            self.release_polls = None
            if self.swap_session:
                self.agent["agent_session"] = {"agent": self.agent["agent"], "kind": "id",
                                               "value": "other-session"}
            return {"root_pane": {"pane_id": self.agent["pane_id"]}}
        if args[:2] == ("agent", "read"):
            return f"A brief filename in old screen text\n\n› {self.draft or 'Ask Codex to do anything'}\n\n  fixture model\n"
        if args[:2] == ("agent", "prompt"):
            self.prompts.append(args)
            text = args[3]
            self.agent["revision"] += 1
            if self.mode == "submitted":
                self.append(text)
                self.agent.update(agent_status="working", state_change_seq=6)
            elif self.mode in ("pending", "moved_pending"):
                self.draft = text
                if self.mode == "moved_pending":
                    self.agent["pane_id"] = "moved-pane"
            elif self.mode == "human":
                self.draft = "An unrelated human draft"
            elif self.mode == "queued":
                with closing(sqlite3.connect(Path(os.environ["CODEX_HOME"]) / "queue_1.sqlite")) as db:
                    db.execute("INSERT INTO queued_items VALUES (?, ?, ?)", ("queue-a", "session-a", json.dumps({"input": [{"text": text}]})))
                    db.commit()
            elif self.mode == "blocked_after_paste":
                self.draft = text
                self.agent["agent_status"] = "blocked"
            elif self.mode == "working_without_receipt":
                self.agent.update(agent_status="working", state_change_seq=6)
            return {"type": "agent_prompted", "agent": dict(self.agent)}
        if args[:2] == ("agent", "send-keys"):
            self.keys.append(args)
            if self.mode in ("pending", "moved_pending"):
                self.append(self.draft)
                self.draft = ""
                self.agent.update(agent_status="working", state_change_seq=7)
            return {"type": "agent_keys_sent"}
        raise AssertionError(args)


class SubmissionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.env = patch.dict(os.environ, {"CODEX_HOME": str(self.root)})
        self.env.start()
        self.addCleanup(self.env.stop)
        self.transport = Transport(self.root)
        self.wait = patch.object(submission, "wait_receipt", side_effect=lambda call, record, text: submission.receipt(call, record, text))
        self.wait.start()
        self.addCleanup(self.wait.stop)

    def send(self, text="Read /tmp/unique-task-1.md", **kwargs):
        return submission.submit(self.transport, "session-a", text, self.root / "receipts", **kwargs)

    def test_confirmed_submission_is_not_pasted_twice(self):
        self.assertEqual(self.send()["state"], "submitted")
        self.assertEqual(self.send()["state"], "submitted")
        self.assertEqual(len(self.transport.prompts), 1)
        self.assertEqual(self.transport.keys, [])

    def test_raw_ack_revision_and_visible_filename_are_not_delivery(self):
        self.transport.mode = "stalled"
        result = self.send("A brief filename in old screen text")
        self.assertEqual(result["state"], "unconfirmed")
        self.send("A brief filename in old screen text")
        self.assertEqual(len(self.transport.prompts), 1)
        self.assertEqual(self.transport.keys, [])

    def test_exact_pending_draft_is_submitted_once_without_repaste(self):
        self.transport.mode = "pending"
        result = self.send()
        self.assertEqual(result["state"], "submitted")
        self.assertEqual(len(self.transport.prompts), 1)
        self.assertEqual(self.transport.keys, [("agent", "send-keys", "pane-a", "right", "enter")])
        self.send()
        self.assertEqual(len(self.transport.keys), 1)

    def test_recovery_is_bounded_even_when_enter_is_not_consumed(self):
        self.transport.mode = "pending"
        self.transport.append = lambda _: None
        self.assertEqual(self.send()["state"], "unconfirmed")
        self.assertEqual(self.send()["state"], "unconfirmed")
        self.assertEqual((len(self.transport.prompts), len(self.transport.keys)), (1, 1))

    def test_moved_session_is_resolved_before_send_and_recovery(self):
        self.transport.agent["pane_id"] = "new-pane"
        self.transport.mode = "moved_pending"
        self.assertEqual(self.send()["state"], "submitted")
        self.assertEqual(self.transport.prompts[0][2], "new-pane")
        self.assertEqual(self.transport.keys[0][2], "moved-pane")

    def test_busy_old_turn_is_not_a_receipt_or_a_recovery_target(self):
        self.transport.agent["agent_status"] = "working"
        self.transport.mode = "pending"
        self.transport.append("Read /tmp/unique-task-1.md")
        result = self.send()
        self.assertEqual(result["state"], "unconfirmed")
        self.assertIn("older turn", result["evidence"])
        self.assertNotIn("--wait", self.transport.prompts[0])
        self.assertEqual(self.transport.keys, [])

    def test_working_transition_without_message_receipt_is_unconfirmed(self):
        self.transport.mode = "working_without_receipt"
        self.assertEqual(self.send()["state"], "unconfirmed")
        self.assertEqual(self.transport.keys, [])

    def test_busy_queue_receipt_is_distinct_from_a_submitted_turn(self):
        self.transport.agent["agent_status"] = "working"
        self.transport.mode = "queued"
        self.assertEqual(self.send()["state"], "queued")
        self.assertEqual(self.send()["state"], "queued")
        self.assertEqual(len(self.transport.prompts), 1)
        self.assertEqual(self.transport.keys, [])

    def test_busy_input_receipt_does_not_claim_a_new_turn(self):
        self.transport.agent["agent_status"] = "working"
        result = self.send()
        self.assertEqual(result["state"], "accepted_while_busy")
        self.assertEqual(self.transport.keys, [])

    def test_focused_busy_coordinator_accepts_callback_without_recovery_keys(self):
        self.transport.agent.update(agent_status="working", focused=True)
        self.assertEqual(self.send()["state"], "accepted_while_busy")
        self.assertEqual(len(self.transport.prompts), 1)
        self.assertEqual(self.transport.keys, [])

    def test_focused_busy_coordinator_can_acknowledge_queue_receipt(self):
        self.transport.agent.update(agent_status="working", focused=True)
        self.transport.mode = "queued"
        self.assertEqual(self.send()["state"], "queued")
        self.assertEqual(self.transport.keys, [])

    def test_focused_busy_draft_or_unknown_composer_is_not_touched(self):
        self.transport.agent.update(agent_status="working", focused=True)
        self.transport.draft = "Human draft"
        with self.assertRaises(submission.Unconfirmed):
            self.send()
        with patch.object(submission, "composer", return_value=None), self.assertRaises(submission.Unconfirmed):
            self.send()
        self.assertEqual((self.transport.prompts, self.transport.keys), ([], []))

    def test_focused_idle_exact_pending_draft_is_recovered(self):
        self.transport.mode = "pending"
        self.transport.agent["focused"] = True
        self.transport.draft = "Known raw callback"
        result = self.send("Known raw callback", recover_only=True)
        self.assertEqual(result["state"], "submitted")
        self.assertEqual(self.transport.keys, [("agent", "send-keys", "pane-a", "right", "enter")])

    def test_human_draft_and_blocked_ui_are_never_touched(self):
        for key, value in (("agent_status", "blocked"), ("agent_status", "unknown")):
            with self.subTest(key=key, value=value):
                original = self.transport.agent[key]
                self.transport.agent[key] = value
                with self.assertRaises(submission.Unconfirmed):
                    self.send()
                self.transport.agent[key] = original
        self.transport.draft = "A human draft"
        with self.assertRaises(submission.Unconfirmed):
            self.send()
        self.assertEqual((self.transport.prompts, self.transport.keys), ([], []))

    def test_unrelated_draft_or_new_dialog_after_send_is_not_submitted(self):
        for mode in ("human", "blocked_after_paste"):
            with self.subTest(mode=mode):
                self.transport.mode = mode
                self.assertEqual(self.send(text=mode)["state"], "unconfirmed")
                self.assertEqual(self.transport.keys, [])
                self.transport.draft = ""
                self.transport.agent["agent_status"] = "idle"

    def test_recover_raw_existing_draft_never_pastes(self):
        self.transport.mode = "pending"
        self.transport.draft = "Known raw callback"
        self.assertEqual(self.send("Known raw callback", recover_only=True)["state"], "submitted")
        self.assertEqual(self.transport.prompts, [])
        self.assertEqual(len(self.transport.keys), 1)

    def test_retry_after_prepaste_refusal_pastes_once(self):
        # a record only recover_only marked: attempted, but no transport and no queue_ids
        path = submission.relay_path("session-a", "Read /tmp/unique-task-1.md", self.root / "receipts")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"attempted": True, "state": "unconfirmed", "started_working": False}))
        self.assertEqual(self.send(recover_only=True)["state"], "submitted")
        self.assertEqual(len(self.transport.prompts), 1)

    def test_retry_never_pastes_after_attempted_paste(self):
        self.transport.mode = "stalled"
        self.send()
        self.assertEqual(self.send(recover_only=True)["state"], "unconfirmed")
        self.assertEqual((len(self.transport.prompts), len(self.transport.keys)), (1, 0))

    def test_session_replacement_aborts_recovery(self):
        self.transport.mode = "pending"
        original = self.transport.__call__
        def call(*args, **kwargs):
            result = original(*args, **kwargs)
            if args[:2] == ("agent", "prompt"):
                self.transport.agent["agent_session"]["value"] = "replacement"
            return result
        with self.assertRaises(submission.Unconfirmed):
            submission.submit(call, "session-a", "Known message", self.root / "receipts")
        self.assertEqual(self.transport.keys, [])

    def test_duplicate_session_matches_refuse_input(self):
        original = self.transport.__call__
        def call(*args, **kwargs):
            result = original(*args, **kwargs)
            if args[:2] == ("agent", "list"):
                result["agents"] *= 2
            return result
        with self.assertRaises(submission.Unconfirmed):
            submission.submit(call, "session-a", "Known message", self.root / "receipts")
        self.assertEqual(self.transport.prompts, [])

    def test_managed_delivery_and_retry_do_not_run_auto_commit_in_tests(self):
        self.transport.mode = "stalled"
        w = {"session": "session-a", "brief": "/tmp/unique-task-1.md", "seq": 1, "report": "/tmp/report.md", "state": "sending"}
        with patch.object(herd, "herdr", self.transport), patch.object(herd, "STATE_HOME", self.root / "god"), patch.object(herd, "auto_commit") as commit, patch.object(herd, "update") as update:
            for state in ("sending", "unconfirmed"):
                w["state"] = state
                with self.assertRaises(herd.Fail) as raised:
                    herd.deliver(self.root, "worker", w)
                self.assertEqual(raised.exception.code, 75)
            self.assertEqual(len(self.transport.prompts), 1)
            self.assertTrue(commit.called)
            self.assertTrue(all(call.kwargs["state"] == "unconfirmed" for call in update.call_args_list))

    def test_prepaste_refusal_is_undelivered_and_retry_delivers(self):
        w = {"session": "session-a", "brief": "/tmp/unique-task-1.md", "seq": 1, "report": "/tmp/report.md",
             "state": "sending"}
        self.transport.draft = "A human draft"
        with patch.object(herd, "herdr", self.transport), patch.object(herd, "STATE_HOME", self.root / "god"), \
                patch.object(herd, "auto_commit"), patch.object(herd, "update") as update:
            with self.assertRaises(herd.Fail) as raised:
                herd.deliver(self.root, "worker", w)
            self.assertEqual(raised.exception.code, 75)
            self.assertIn("no input sent", str(raised.exception))
            self.assertEqual(update.call_args.kwargs["state"], "undelivered")
            self.transport.draft = ""
            w["state"] = "undelivered"
            herd.deliver(self.root, "worker", w)
            self.assertEqual(update.call_args.kwargs["state"], "working")
        self.assertEqual(len(self.transport.prompts), 1)
        self.assertEqual(self.transport.keys, [])

    def test_quiet_wait_keeps_refused_sends_retryable(self):
        with patch.object(herd, "herdr", self.transport), patch.object(herd, "STATE_HOME", self.root / "god"), \
                patch.object(herd, "auto_commit"), patch.object(herd, "update") as update:
            with herd.Ledger(self.root) as ledger:
                ledger.data["workers"]["worker"] = {"seq": 1, "state": "undelivered"}
            herd.finish_wait(self.root, "worker", {"seq": 1, "state": "undelivered",
                                                   "report": "/tmp/report.md"}, "quiet")
            self.assertEqual(herd.worker(self.root, "worker"),
                             {"seq": 1, "state": "undelivered", "last_wait": "quiet"})
            w = {"session": "session-a", "brief": "/tmp/unique-task-1.md", "seq": 1,
                 "report": "/tmp/report.md", "state": "undelivered"}
            herd.retry_send(self.root, "worker", w)
            self.assertEqual(update.call_args.kwargs["state"], "working")
            self.assertEqual(len(self.transport.prompts), 1)
            self.transport.mode = "stalled"
            other = {**w, "brief": "/tmp/unique-task-2.md", "state": "unconfirmed"}
            with self.assertRaises(herd.Fail) as raised:
                herd.retry_send(self.root, "worker", other)
            self.assertNotIn("nothing unconfirmed to retry", str(raised.exception))
            self.assertEqual((len(self.transport.prompts), len(self.transport.keys)), (1, 0))
            herd.finish_wait(self.root, "worker", {"seq": 1, "state": "unconfirmed",
                                                   "report": "/tmp/report.md"}, "stuck")
            self.assertEqual(herd.worker(self.root, "worker")["last_wait"], "stuck")
            with herd.Ledger(self.root) as ledger:
                ledger.data["workers"]["worker"]["state"] = "working"
            herd.finish_wait(self.root, "worker", {"seq": 1, "state": "working",
                                                   "report": "/tmp/report.md"}, "quiet")
            self.assertEqual(herd.worker(self.root, "worker")["state"], "quiet")
            herd.finish_wait(self.root, "worker", {"seq": 1, "state": "undelivered",
                                                   "report": "/tmp/report.md"}, "done")
            self.assertEqual(herd.worker(self.root, "worker")["state"], "done")

    def test_null_session_send_is_undelivered_then_retry_delivers(self):
        w = {"session": None, "pane": "pane-a", "kind": "codex", "brief": "/tmp/unique-task-1.md",
             "seq": 1, "report": "/tmp/report.md", "state": "sending"}
        session_ref = self.transport.agent.pop("agent_session")
        with patch.object(herd, "herdr", self.transport), patch.object(herd, "STATE_HOME", self.root / "god"), \
                patch.object(herd, "auto_commit"), patch.object(herd, "update") as update:
            with self.assertRaises(herd.Fail) as raised:
                herd.deliver(self.root, "worker", w)
            self.assertEqual(raised.exception.code, 75)
            self.assertIn("nothing was sent", str(raised.exception))
            self.assertNotIn("TypeError", str(raised.exception))
            self.assertEqual(update.call_args.kwargs["state"], "undelivered")
            self.transport.agent["agent_session"] = session_ref
            w["state"] = "undelivered"
            herd.retry_send(self.root, "worker", w)
            self.assertEqual(update.call_args_list[-2].kwargs, {"session": "session-a"})
            self.assertEqual(update.call_args.kwargs["state"], "working")
        self.assertEqual(len(self.transport.prompts), 1)
        self.assertEqual(self.transport.keys, [])

    def test_restart_rebuilds_argv_keeps_task_and_refuses(self):
        profiles = {"pi": {"kind": "pi", "args": ["--model", "zai/glm-5.3-flash"], "max": None},
                    "pigo": {"kind": "pi", "args": ["--model", "opencode-go/beam-free",
                                                    "--thinking", "xhigh"], "max": None},
                    "sol": {"kind": "codex", "args": ["--model", "gpt-6.2-sol"], "max": None}}
        root = self.root / "proj"
        self.transport.agent.update(agent="pi",
                                    agent_session={"agent": "pi", "kind": "path", "value": "/ses/re-go.jsonl"})
        args = argparse.Namespace(name="re-go", profile="pigo", force=False, timeout=120)
        countdown = {"polls": 2}

        def fake_terminate(pid):
            self.transport.release_polls = countdown["polls"]
            return True

        with patch.object(herd, "load_profiles", return_value=profiles), \
                patch.object(herd, "worker_pids", return_value=[4321]) as pids, \
                patch.object(herd, "terminate", side_effect=fake_terminate), \
                patch.object(herd.time, "sleep"), \
                patch.object(herd, "god_root", return_value=root), \
                patch.object(herd, "require_god"), \
                patch.object(herd, "STATE_HOME", self.root / "state"), \
                patch.object(herd, "auto_commit") as commit, \
                patch.object(herd, "out") as printed, \
                patch.object(herd, "herdr", self.transport):
            with herd.Ledger(root) as ledger:
                ledger.data["workers"]["re-go"] = {"kind": "pi", "profile": "pi", "pane": "pane-a",
                    "session": "/ses/re-go.jsonl", "seq": 3, "state": "done",
                    "report": "/tmp/report.md", "brief": "/tmp/brief.md", "token": "REPORT-END-abc"}
            herd.cmd_restart(args)
            self.assertEqual(list(self.transport.starts[0][2:]), ["re-go", "--kind", "pi", "--pane", "pane-a",
                "--timeout", "120000", "--", "--model", "opencode-go/beam-free", "--thinking", "xhigh",
                "--session", "/ses/re-go.jsonl"])
            self.assertEqual(pids.call_args.args, ("re-go", "pi", "pane-a", "/ses/re-go.jsonl"))
            self.assertEqual(commit.call_count, 1)
            self.assertIn("restart re-go", commit.call_args.args[1])
            self.assertEqual(printed.call_args.args[0]["profile"], "pigo")
            row = herd.read_ledger(root)["workers"]["re-go"]
            self.assertEqual((row["seq"], row["report"], row["token"], row["profile"], row["session"]),
                             (3, "/tmp/report.md", "REPORT-END-abc", "pigo", "/ses/re-go.jsonl"))
            self.transport.starts.clear()
            self.transport.agent["agent_status"] = "working"
            with self.assertRaises(herd.Fail) as raised:
                herd.cmd_restart(args)
            self.assertIn("--force", str(raised.exception))
            self.transport.agent["agent_status"] = "idle"
            with self.assertRaises(herd.Fail) as raised:
                herd.cmd_restart(argparse.Namespace(**{**vars(args), "profile": "sol"}))
            self.assertIn("kind change needs a fresh worker", str(raised.exception))
            self.assertEqual(pids.call_count, 1)
            self.transport.swap_session = True
            with self.assertRaises(herd.Fail) as raised:
                herd.cmd_restart(args)
            self.assertIn("resume failed", str(raised.exception))
            self.assertEqual(len(self.transport.starts), 1)
            self.assertEqual(list(self.transport.starts[0][2:]), ["re-go", "--kind", "pi", "--pane", "pane-a",
                "--timeout", "120000", "--", "--model", "opencode-go/beam-free", "--thinking", "xhigh",
                "--session", "/ses/re-go.jsonl"])
            self.assertEqual(commit.call_count, 1)
            row = herd.read_ledger(root)["workers"]["re-go"]
            self.assertEqual((row["profile"], row["session"]), ("pigo", "/ses/re-go.jsonl"))
            # release_polls None keeps the agent listed forever, so the release wait must time out
            self.transport.starts.clear()
            self.transport.swap_session = False
            self.transport.agent["agent_session"] = {"agent": "pi", "kind": "path", "value": "/ses/re-go.jsonl"}
            countdown["polls"] = None
            with self.assertRaises(herd.Fail) as raised:
                herd.cmd_restart(args)
            self.assertIn("still lists an agent in pane pane-a", str(raised.exception))
            self.assertEqual(self.transport.starts, [])

    def test_resume_args_per_kind(self):
        self.assertEqual(herd.resume_args("pi", "/ses/x.jsonl"), ["--session", "/ses/x.jsonl"])
        self.assertEqual(herd.resume_args("claude", "abc"), ["--resume", "abc"])
        self.assertEqual(herd.resume_args("codex", "abc"), ["resume", "abc"])
        self.assertEqual(herd.resume_args("omp", "abc"), ["--resume=abc"])
        self.assertIsNone(herd.resume_args("hermes", "abc"))

    def test_worker_pids_finds_env_pane_or_refuses(self):
        profiles = {"pi": {"kind": "pi", "args": ["--model", "zai/glm-5.3-flash"], "max": None}}
        root = self.root / "proj"
        self.transport.agent.update(agent="pi",
                                    agent_session={"agent": "pi", "kind": "path", "value": "/ses/re-go.jsonl"})
        proc = self.root / "proc"

        def mkproc(pid, env, cmdline, comm="pi"):
            d = proc / str(pid)
            d.mkdir(parents=True)
            (d / "comm").write_text(comm + "\n")
            (d / "environ").write_bytes(b"\x00".join(f"{k}={v}".encode() for k, v in env.items()) + b"\x00")
            (d / "cmdline").write_bytes(b"\x00".join(a.encode() for a in cmdline) + b"\x00")

        mkproc(100, {"HERD_WORKER": "re-go", "HERDR_PANE_ID": "w1:p1"},
               ["pi", "--model", "zai/glm-5.3-flash", "--session", "/ses/re-go.jsonl"])
        mkproc(200, {"HERDR_PANE_ID": "wM:p1PA"},
               ["pi", "--model", "zai/glm-5.3-flash", "--session", "/ses/re-go.jsonl"])
        mkproc(300, {"HERDR_PANE_ID": "wM:p1PA"},
               ["pi", "--model", "zai/glm-5.3-flash", "--session", "/ses/re-go.jsonl"])
        mkproc(400, {"HERDR_PANE_ID": "wM:p1PA"},
               ["pi", "--model", "zai/glm-5.3-flash", "--session", "/ses/other.jsonl"])
        mkproc(500, {"HERDR_PANE_ID": "w9:p9"},
               ["pi", "--model", "zai/glm-5.3-flash", "--session", "/ses/re-go.jsonl"])
        (proc / "999").mkdir()
        (proc / "999/comm").write_text("pi\n")
        self.assertEqual(herd.worker_pids("re-go", "pi", proc=proc), [100])
        import shutil
        shutil.rmtree(proc / "100")
        self.assertEqual(herd.worker_pids("re-go", "pi", "wM:p1PA", "/ses/re-go.jsonl", proc=proc), [200, 300])

        args = argparse.Namespace(name="re-go", profile="pi", force=False, timeout=120)
        real_pids = herd.worker_pids
        seen = {}

        def spy(name, binary, pane=None, session=None):
            seen.update(name=name, binary=binary, pane=pane, session=session)
            return real_pids(name, binary, pane, session, proc=proc)

        with patch.object(herd, "load_profiles", return_value=profiles), \
                patch.object(herd, "worker_pids", spy), \
                patch.object(herd, "terminate", side_effect=lambda pid: setattr(self.transport, "release_polls", 0) or True), \
                patch.object(herd.time, "sleep"), \
                patch.object(herd, "god_root", return_value=root), \
                patch.object(herd, "require_god"), \
                patch.object(herd, "STATE_HOME", self.root / "state"), \
                patch.object(herd, "auto_commit"), \
                patch.object(herd, "herdr", self.transport):
            with herd.Ledger(root) as ledger:
                ledger.data["workers"]["re-go"] = {"kind": "pi", "profile": "pi", "pane": "wM:p1PA",
                    "session": "/ses/re-go.jsonl", "seq": 3, "state": "done"}
            with self.assertRaises(herd.Fail) as raised:
                herd.cmd_restart(args)
            self.assertIn("2 pi processes match re-go in pane wM:p1PA", str(raised.exception))
            self.assertEqual(seen, {"name": "re-go", "binary": "pi", "pane": "wM:p1PA",
                                    "session": "/ses/re-go.jsonl"})
            shutil.rmtree(proc / "300")
            self.transport.release_polls = 1
            herd.cmd_restart(args)
            # with the ambiguous duplicate gone, the pane fallback drives a full restart
            self.assertEqual(len(self.transport.starts), 1)
            shutil.rmtree(proc / "200")
            self.transport.starts.clear()
            self.transport.release_polls = 1
            with self.assertRaises(herd.Fail) as raised:
                herd.cmd_restart(args)
            # pid 500 holds the session but lives in a foreign pane; the finder never touches it
            self.assertIn("no pi process found for re-go", str(raised.exception))
            self.assertEqual(self.transport.starts, [])

    def test_managed_alias_reuse_does_not_retarget_a_moved_session(self):
        wrong = {**self.transport.agent, "pane_id": "old-pane", "name": "worker",
                 "agent_session": {"agent": "codex", "kind": "id", "value": "different-session"}}
        target = {**self.transport.agent, "pane_id": "moved-pane", "name": "another-name"}
        w = {"pane": "old-pane", "session": "session-a", "kind": "codex"}
        with patch.object(herd, "agent_get", return_value=wrong), patch.object(herd, "herdr", return_value={"agents": [wrong, target]}) as call, patch.object(herd, "update"):
            self.assertEqual(herd.resolve(self.root, "worker", w)["pane_id"], "moved-pane")
            self.assertEqual(w["pane"], "moved-pane")
            call.assert_called_once_with("agent", "list")

    def test_every_receipt_directory_is_watched(self):
        libc = Mock()
        libc.inotify_init1.return_value = 123
        libc.inotify_add_watch.return_value = 1
        record = {"identity": submission.identity(self.transport.agent)}
        with patch.object(submission.ctypes, "CDLL", return_value=libc), patch.object(submission, "transcript", return_value=self.root / "sessions/session.jsonl"), patch.object(submission, "receipt", return_value=("submitted", "native receipt")), patch.object(submission.os, "close"):
            self.assertEqual(WAIT_RECEIPT(self.transport, record, "message"), ("submitted", "native receipt"))
        self.assertEqual(libc.inotify_add_watch.call_count, 2)
        self.assertEqual([call.args[1] for call in libc.inotify_add_watch.call_args_list], [os.fsencode(self.root), os.fsencode(self.root / "sessions")])


class OMPTransport(Transport):
    def __init__(self, root):
        super().__init__(root)
        self.agent.update(agent="omp", agent_session={"agent": "omp", "kind": "path", "value": str(self.path)})
        self.wrap = False

    def append(self, text):
        event = json.loads((HERE / "fixtures/omp-user-message.json").read_text())
        event["message"]["content"][0]["text"] = text
        with self.path.open("a") as stream:
            stream.write(json.dumps(event) + "\n")

    def __call__(self, *args, **kwargs):
        if args[:2] == ("agent", "read"):
            draft = self.draft
            if self.wrap and " " in draft:
                first, rest = draft.split(" ", 1)
                draft = first + "\n  " + rest
            return (HERE / "fixtures/omp-composer.txt").read_text().format(draft=draft)
        return super().__call__(*args, **kwargs)


class OMPTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        env = patch.dict(os.environ, {"CODEX_HOME": str(self.root)})
        env.start()
        self.addCleanup(env.stop)
        self.transport = OMPTransport(self.root)
        wait = patch.object(submission, "wait_receipt", side_effect=lambda call, record, text: submission.receipt(call, record, text))
        wait.start()
        self.addCleanup(wait.stop)

    def send(self, text="Read /tmp/unique-task-1.md", **kwargs):
        return submission.submit(self.transport, str(self.transport.path), text, self.root / "receipts", **kwargs)


    def test_native_omp_user_message_is_a_receipt_without_duplicate_send(self):
        self.assertEqual(self.send()["state"], "submitted")
        self.assertEqual(self.send()["state"], "submitted")
        self.assertEqual(len(self.transport.prompts), 1)
        self.assertEqual(self.transport.keys, [])

    def test_exact_single_line_omp_draft_recovers_once(self):
        self.transport.mode = "pending"
        self.assertEqual(self.send()["state"], "submitted")
        self.send()
        self.assertEqual((len(self.transport.prompts), len(self.transport.keys)), (1, 1))

    def test_busy_omp_queue_stays_unconfirmed_until_user_input_is_recorded(self):
        self.transport.agent["agent_status"] = "working"
        self.transport.mode = "pending"
        self.assertEqual(self.send()["state"], "unconfirmed")
        self.assertEqual(self.transport.keys, [])
        self.transport.append("Read /tmp/unique-task-1.md")
        self.assertEqual(self.send()["state"], "accepted_while_busy")
        self.assertEqual(len(self.transport.prompts), 1)

    def test_focused_busy_omp_accepts_a_recorded_callback(self):
        self.transport.agent.update(agent_status="working", focused=True)
        self.assertEqual(self.send()["state"], "accepted_while_busy")
        self.assertEqual(self.transport.keys, [])

    def test_wrapped_and_multiline_omp_drafts_are_not_recovered(self):
        self.transport.mode = "pending"
        for text, wrap in (("Wrapped message", True), ("First line\nSecond line", False)):
            with self.subTest(text=text):
                self.transport.wrap = wrap
                self.transport.draft = ""
                self.assertEqual(self.send(text)["state"], "unconfirmed")
                self.assertEqual(self.send(text)["state"], "unconfirmed")
                self.assertEqual(self.transport.keys, [])
        self.assertEqual(len(self.transport.prompts), 2)

    def test_human_omp_draft_or_blocked_ui_is_not_touched(self):
        self.transport.draft = "The owner's unrelated draft"
        with self.assertRaises(submission.Unconfirmed):
            self.send()
        self.transport.agent["agent_status"] = "blocked"
        with self.assertRaises(submission.Unconfirmed):
            self.send()
        self.assertEqual((self.transport.prompts, self.transport.keys), ([], []))

class FreshCodexTransport(Transport):
    """a codex spawned seconds ago: herdr reports no session until the first message makes a thread"""

    def __init__(self, root):
        super().__init__(root)
        self.agent.pop("agent_session")
        self.start_timeout = False
        self.drop_line = False

    def __call__(self, *args, parse=True, timeout=None):
        if args[:2] == ("agent", "start"):
            self.starts.append(args)
            self.release_polls = None
            if not self.drop_line:
                self.append(args[-1])
            self.agent["agent_session"] = {"agent": "codex", "kind": "id", "value": "session-a"}
            self.agent["agent_status"] = "working"
            if self.start_timeout:
                raise herd.HerdrError("agent_not_ready", "agent_not_ready: the agent is not ready yet")
            return {"root_pane": {"pane_id": self.agent["pane_id"]}}
        return super().__call__(*args, parse=parse, timeout=timeout)


class FreshCodexTests(unittest.TestCase):
    PROFILES = {"sol": {"kind": "codex", "args": ["--model", "gpt-6.2-sol"], "max": None}}

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        env = patch.dict(os.environ, {"CODEX_HOME": str(self.root)})
        env.start()
        self.addCleanup(env.stop)
        self.transport = FreshCodexTransport(self.root)
        wait = patch.object(submission, "wait_receipt", side_effect=lambda call, record, text: submission.receipt(call, record, text))
        wait.start()
        self.addCleanup(wait.stop)

    def deliver(self, transport=None):
        transport = transport or self.transport
        w = {"session": None, "pane": "pane-a", "kind": "codex", "profile": "sol",
             "brief": "/tmp/unique-task-1.md", "seq": 4, "report": "/tmp/report.md", "state": "sending"}
        with patch.object(herd, "load_profiles", return_value=self.PROFILES), \
                patch.object(herd, "worker_pids", return_value=[4321]), \
                patch.object(herd.Procs, "start", return_value="birth-a"), \
                patch.object(herd, "terminate", side_effect=lambda pid: setattr(transport, "release_polls", 0) or True), \
                patch.object(herd.time, "sleep"), \
                patch.object(herd, "STATE_HOME", self.root / "god"), \
                patch.object(herd, "auto_commit"), \
                patch.object(herd, "update") as update, \
                patch.object(herd, "out") as printed, \
                patch.object(herd, "herdr", transport):
            herd.deliver(self.root, "worker", w)
        return update, printed

    def test_fresh_codex_gets_the_line_as_its_first_prompt(self):
        update, printed = self.deliver()
        self.assertEqual(len(self.transport.starts), 1)
        self.assertEqual(list(self.transport.starts[0][2:]), ["worker", "--kind", "codex", "--pane", "pane-a",
            "--timeout", "120000", "--", "--model", "gpt-6.2-sol",
            "Read and carry out the task in /tmp/unique-task-1.md. Its Report section says how to finish."])
        self.assertEqual(self.transport.prompts, [])
        self.assertEqual(update.call_args.kwargs, {"state": "working", "session": "session-a",
                                                 "started_working": True, "delivery_confirmed": 4,
                                                 "first_prompt_phase": "accepted"})
        self.assertEqual(printed.call_args.args[0]["session"], "session-a")
        self.assertEqual(printed.call_args.args[0]["delivery"], "submitted")

    def test_codex_with_a_session_still_goes_through_the_composer(self):
        filled = tempfile.TemporaryDirectory()
        self.addCleanup(filled.cleanup)
        env = patch.dict(os.environ, {"CODEX_HOME": filled.name})
        env.start()
        self.addCleanup(env.stop)
        normal = Transport(Path(filled.name))
        update, printed = self.deliver(normal)
        self.assertEqual(normal.starts, [])
        self.assertEqual(len(normal.prompts), 1)
        self.assertEqual(printed.call_args.args[0]["next"], "herd wait worker  (Bash run_in_background)")
        self.assertTrue(any(c.kwargs.get("state") == "working" for c in update.call_args_list))

    def test_start_without_the_line_in_the_rollout_stays_unconfirmed(self):
        self.transport.drop_line = True
        with self.assertRaises(herd.Fail) as raised:
            self.deliver()
        self.assertEqual(raised.exception.code, 75)
        self.assertIn("not in worker's rollout", str(raised.exception))
        self.assertEqual(len(self.transport.starts), 1)
        self.assertEqual(self.transport.prompts, [])

    def test_crash_after_first_prompt_recovers_original_receipt_from_ledger(self):
        w = {"session": None, "pane": "pane-a", "kind": "codex", "profile": "sol", "decision": "worker/3",
             "brief": "/tmp/unique-task-1.md", "seq": 4, "report": "/tmp/report.md", "state": "sending"}
        with patch.object(herd, "load_profiles", return_value=self.PROFILES), \
                patch.object(herd, "worker_pids", return_value=[4321]), \
                patch.object(herd.Procs, "start", return_value="birth-a"), \
                patch.object(herd, "terminate", side_effect=lambda pid: setattr(self.transport, "release_polls", 0) or True), \
                patch.object(herd.time, "sleep"), patch.object(herd, "STATE_HOME", self.root / "god"), \
                patch.object(herd, "herdr", self.transport):
            with herd.Ledger(self.root) as ledger:
                ledger.data["workers"]["worker"] = w.copy()

            def interrupted(*_):
                persisted = herd.worker(self.root, "worker")
                self.assertEqual((persisted["first_prompt"], persisted["state"]), (4, "unconfirmed"))
                self.assertEqual(persisted["first_prompt_phase"], "issued")
                self.assertEqual(len(self.transport.starts), 1)
                raise RuntimeError("crash after start and before receipt")

            with patch.object(herd, "recover_first_prompt", side_effect=interrupted):
                with self.assertRaisesRegex(RuntimeError, "crash after start"):
                    herd.deliver(self.root, "worker", w)
            with patch.object(herd, "agent_get", return_value=None):
                with self.assertRaisesRegex(herd.Fail, "no visible session receipt"):
                    herd.retry_send(self.root, "worker", herd.worker(self.root, "worker"))
            self.assertEqual(herd.worker(self.root, "worker")["state"], "unconfirmed")
            args = argparse.Namespace(name="worker", seq=4, session="absent")
            with patch.object(herd, "god_root", return_value=self.root), patch.object(herd, "require_god"):
                with self.assertRaisesRegex(herd.Fail, "no user-message receipt"):
                    herd.cmd_reconcile_first_prompt(args)
                args.session = "session-a"
                raw = self.transport.path.read_text()
                self.transport.path.write_text(raw.replace("Read and carry out", "Quoted: Read and carry out"))
                with self.assertRaisesRegex(herd.Fail, "no user-message receipt"):
                    herd.cmd_reconcile_first_prompt(args)
                self.transport.path.write_text(raw)
                herd.cmd_reconcile_first_prompt(args)
            self.assertEqual(herd.worker(self.root, "worker")["delivery_confirmed"], 4)
        self.assertEqual(len(self.transport.starts), 1)
        self.assertEqual(self.transport.prompts, [])

    def test_readiness_timeout_with_the_line_working_is_delivered(self):
        self.transport.start_timeout = True
        update, printed = self.deliver()
        self.assertEqual(len(self.transport.starts), 1)
        self.assertEqual(update.call_args.kwargs["state"], "working")
        self.assertEqual(printed.call_args.args[0]["delivery"], "submitted")
        self.assertTrue(any(c.kwargs.get("state") == "working" for c in update.call_args_list))

    def prelaunch_retry(self, interruption):
        w = {"session": None, "pane": "pane-a", "kind": "codex", "profile": "sol", "decision": "worker/3",
             "brief": "/tmp/unique-task-1.md", "seq": 4, "report": "/tmp/report.md", "state": "sending"}
        old_alive = True

        def terminate(_pid):
            nonlocal old_alive
            if interruption == "signal" and stopped.call_count == 1:
                return False
            old_alive = False
            self.transport.release_polls = 0
            return True

        real_wait = herd.wait_agent_released
        start_attempts = 0

        def wait(pane):
            self.assertTrue(real_wait(pane))
            if interruption == "crash" and released.call_count == 1:
                raise RuntimeError("crash before issuing start")
            return True

        def transport(*args, **kwargs):
            nonlocal start_attempts
            if args[:2] == ("agent", "start"):
                start_attempts += 1
                if interruption == "client" and start_attempts == 1:
                    raise FileNotFoundError("herdr executable unavailable")
            return self.transport(*args, **kwargs)

        with patch.object(herd, "load_profiles", return_value=self.PROFILES), \
                patch.object(herd, "worker_pids", side_effect=lambda *_: [4321] if old_alive else []), \
                patch.object(herd.Procs, "start", side_effect=lambda *_: "birth-a" if old_alive else None), \
                patch.object(herd, "terminate", side_effect=terminate) as stopped, \
                patch.object(herd, "wait_agent_released", side_effect=wait) as released, \
                patch.object(herd.time, "sleep"), patch.object(herd, "STATE_HOME", self.root / "god"), \
                patch.object(herd, "herdr", transport):
            with herd.Ledger(self.root) as ledger:
                ledger.data["workers"]["worker"] = w.copy()
            error = RuntimeError if interruption == "crash" else herd.Fail
            with self.assertRaises(error):
                herd.deliver(self.root, "worker", w)
            current = herd.worker(self.root, "worker")
            self.assertEqual((current["state"], current["first_prompt_phase"]), ("undelivered", "prepare"))
            self.assertEqual(self.transport.starts, [])
            herd.retry_send(self.root, "worker", current)
            self.assertEqual(herd.worker(self.root, "worker")["delivery_confirmed"], 4)
            self.assertEqual(stopped.call_count, 2 if interruption == "signal" else 1)
        self.assertEqual(len(self.transport.starts), 1)
        self.assertEqual(self.transport.prompts, [])

    def test_crash_before_issuing_start_resumes_with_original_process_gone(self):
        self.prelaunch_retry("crash")

    def test_sigterm_failure_retries_the_original_process(self):
        self.prelaunch_retry("signal")

    def test_missing_herdr_client_proves_start_was_not_executed(self):
        self.prelaunch_retry("client")


class PITransport(Transport):
    def __init__(self, root):
        super().__init__(root)
        self.agent.update(agent="pi", agent_session={"agent": "pi", "kind": "path", "value": str(self.path)})
        self.screen = (HERE / "fixtures/pi-composer-empty.txt").read_text()

    def append(self, text):
        event = {"type": "message", "message": {"role": "user", "content": [{"type": "text", "text": text}]}}
        with self.path.open("a") as stream:
            stream.write(json.dumps(event) + "\n")

    def with_draft(self, draft):
        lines = self.screen.splitlines()
        rules = [i for i, line in enumerate(lines[:-1]) if re.match(r"^\s*[─━═]{3}", line)]
        return "\n".join(lines[:rules[-2] + 1] + [f"  {draft}"] + lines[rules[-1]:])

    def __call__(self, *args, **kwargs):
        if args[:2] == ("agent", "read"):
            return self.screen if not self.draft else self.with_draft(self.draft)
        return super().__call__(*args, **kwargs)


class PITests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        env = patch.dict(os.environ, {"CODEX_HOME": str(self.root)})
        env.start()
        self.addCleanup(env.stop)
        self.transport = PITransport(self.root)
        wait = patch.object(submission, "wait_receipt", side_effect=lambda call, record, text: submission.receipt(call, record, text))
        wait.start()
        self.addCleanup(wait.stop)

    def send(self, text="Read /tmp/unique-task-1.md", **kwargs):
        return submission.submit(self.transport, str(self.transport.path), text, self.root / "receipts", **kwargs)

    def test_pi_empty_composer_pastes_once(self):
        self.assertEqual(self.send()["state"], "submitted")
        self.assertEqual(self.send()["state"], "submitted")
        self.assertEqual(len(self.transport.prompts), 1)
        self.assertEqual(self.transport.keys, [])

    def test_pi_draft_composer_is_never_pasted_over(self):
        self.transport.draft = "The owner's unrelated draft"
        with self.assertRaises(submission.Unconfirmed):
            self.send()
        self.assertEqual(self.transport.prompts, [])


class FakeProcs:
    """a /proc stand-in: pid -> (start time, cmdline, log path)"""

    def __init__(self, alive=None):
        self.alive = dict(alive or {})

    def start(self, pid):
        entry = self.alive.get(str(pid))
        return entry[0] if entry else None

    def cmdline(self, pid):
        entry = self.alive.get(str(pid))
        return entry[1] if entry else ""

    def log(self, pid):
        entry = self.alive.get(str(pid))
        return entry[2] if entry else None


class CheckTests(unittest.TestCase):
    NOW = 1_000_000.0

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name) / "proj"
        self.root.mkdir()
        self.state = self.root / "state"
        self.reports = self.state / "reports"
        self.reports.mkdir(parents=True)
        self.env = patch.object(herd, "STATE_HOME", self.root / "statehome")
        self.env.start()
        self.addCleanup(self.env.stop)

    def worker(self, name, **fields):
        data = herd.read_ledger(self.root)
        data["workers"].setdefault(name, {}).update(fields)
        with herd.Ledger(self.root) as ledger:
            ledger.data["workers"].setdefault(name, {}).update(fields)

    def report(self, name, seq, body):
        path = self.reports / f"{name}-{seq}.md"
        path.write_text(body)
        return str(path)

    def run_check(self, panes, procs=None, free_gb=100.0, avail_gb=20.0, now=None):
        data = herd.load_watch(self.root)
        act, info, finished = herd.check_items(self.root, data, panes, procs or FakeProcs(),
                                               now or self.NOW, free_gb, avail_gb)
        herd.save_watch(self.root, data)
        return act, info, finished

    def done(self, name, seq, status="Status: DONE - x", token="REPORT-END-abc123"):
        self.worker(name, seq=seq, state="working", sent=self.NOW - 60,
                    report=self.report(name, seq, f"{status}\nbody\n{token}\n"), token=token)

    def test_unread_report_and_ack(self):
        self.done("w1", 2)
        act, _, _ = self.run_check({"w1": {"STATUS": "idle"}})
        self.assertTrue(any(l.startswith("REPORT w1 seq 2 unread: Status: DONE - x") for l in act), act)
        herd_data = herd.load_watch(self.root)
        herd_data["seen"]["w1"] = 2
        herd.save_watch(self.root, herd_data)
        act, info, finished = self.run_check({"w1": {"STATUS": "idle"}})
        self.assertFalse([l for l in act if l.startswith("REPORT")])
        self.assertEqual(finished, 1)

    def test_undelivered_and_unconfirmed_sends(self):
        self.worker("w1", seq=3, state="undelivered", sent=self.NOW - 600)
        self.worker("w2", seq=7, state="unconfirmed", sent=self.NOW - 60)
        act, _, _ = self.run_check({"w1": {"STATUS": "idle"}, "w2": {"STATUS": "idle"}})
        self.assertIn("ACTION w1 seq 3 undelivered 10m: herd read w1, then herd send w1 --retry", act)
        self.assertIn("ACTION w2 seq 7 unconfirmed 1m: herd read w2, then herd send w2 --retry", act)

    def test_parked_send_is_quiet(self):
        self.worker("w1", seq=3, state="undelivered", sent=self.NOW - 600)
        data = herd.load_watch(self.root)
        data["parked"]["w1"] = "goes out with the next round"
        herd.save_watch(self.root, data)
        act, info, _ = self.run_check({"w1": {"STATUS": "idle"}})
        self.assertFalse([l for l in act if l.startswith("ACTION w1")])
        self.assertIn("w1: seq 3 undelivered, parked: goes out with the next round", info)

    def acked(self, name, seq):
        data = herd.load_watch(self.root)
        data["seen"][name] = seq
        herd.save_watch(self.root, data)

    def test_blocked_with_a_live_pid_waits(self):
        self.done("w1", 4, status="Status: BLOCKED - waiting on pid 4242 (rebuild) log /tmp/rebuild.log")
        self.acked("w1", 4)
        act, info, _ = self.run_check({"w1": {"STATUS": "idle"}},
                                      FakeProcs({"4242": ("77", "heavy_lock.py run", None)}))
        self.assertFalse([l for l in act if l.startswith("STUCK w1")])
        self.assertIn("w1: seq 4 waits on job 4242", info)
        # an ended job leaves the BLOCKED report stuck again
        act, info, _ = self.run_check({"w1": {"STATUS": "idle"}}, FakeProcs())
        self.assertTrue(any(l.startswith("STUCK w1") for l in act), act)

    def test_blocked_with_nothing_live_is_stuck(self):
        self.done("w1", 4, status="Status: BLOCKED - waiting on the rebuild")
        self.acked("w1", 4)
        act, _, _ = self.run_check({"w1": {"STATUS": "idle"}}, FakeProcs())
        self.assertTrue(any(l.startswith("STUCK w1 idle 1m after BLOCKED seq 4") for l in act), act)

    def test_ended_job_before_and_after_a_newer_send(self):
        data = herd.load_watch(self.root)
        data["jobs"]["555"] = {"first_seen": self.NOW - 900, "last_alive": self.NOW - 300,
                               "role": "holder", "slug": "hull-rupture", "worker": "re-hull-rupture",
                               "start": "12", "log": "/tmp/job.log"}
        herd.save_watch(self.root, data)
        self.worker("re-hull-rupture", seq=9, state="working", sent=self.NOW - 1200)
        act, _, _ = self.run_check({"re-hull-rupture": {"STATUS": "working"}})
        self.assertTrue(any(l.startswith("ACTION job ended about 5m ago: pid 555") and "herd check --handled 555" in l
                            for l in act), act)
        self.worker("re-hull-rupture", seq=10, state="working", sent=self.NOW - 120)
        act, _, _ = self.run_check({"re-hull-rupture": {"STATUS": "working"}})
        self.assertFalse([l for l in act if l.startswith("ACTION job ended")])
        self.assertTrue(herd.load_watch(self.root)["jobs"]["555"].get("handled"), "job should be marked handled")

    def test_ended_job_reports_its_verdict_and_end_time(self):
        log = self.root / "job.log"
        log.write_text("starting\n\x1b[32mPASS 41 tests\x1b[0m\n\x1b[31mFAIL 3 tests\x1b[0m\n\n")
        os.utime(log, (self.NOW - 60, self.NOW - 60))
        data = herd.load_watch(self.root)
        data["jobs"]["555"] = {"first_seen": self.NOW - 900, "last_alive": self.NOW - 600,
                               "role": "holder", "slug": "hull-rupture", "worker": "re-hull-rupture",
                               "start": "12", "log": str(log)}
        herd.save_watch(self.root, data)
        self.worker("re-hull-rupture", seq=9, state="working", sent=self.NOW - 1200)
        act, _, _ = self.run_check({"re-hull-rupture": {"STATUS": "working"}})
        line = next((l for l in act if l.startswith("ACTION job ended")), "")
        self.assertIn("about 1m ago", line)
        self.assertIn("last log line: '", line)
        self.assertIn("FAIL 3 tests'", line)
        self.assertNotIn("\x1b", line)
        self.assertIn("then herd check --handled 555", line)

    def test_last_line_of_a_missing_log_is_empty(self):
        self.assertEqual(herd.last_line(self.root / "nope.log"), "")
        empty = self.root / "empty.log"
        empty.write_text("   \n\n")
        self.assertEqual(herd.last_line(empty), "")
        self.assertEqual(herd.last_line(""), "")

    def test_settled_without_a_report_is_stuck(self):
        self.worker("w1", seq=5, state="working", sent=self.NOW - 3600)
        act, _, _ = self.run_check({"w1": {"STATUS": "idle"}})
        self.assertTrue(any(l.startswith("STUCK w1 settled with no report for seq 5 (60m since send)") for l in act), act)
        self.worker("w1", seq=5, state="working", sent=self.NOW - 5 * 3600)
        act, info, _ = self.run_check({"w1": {"STATUS": "working"}})
        self.assertTrue(any(l.startswith("CHECK w1 working 300m on seq 5") for l in act), act)

    def test_disk_memory_and_gone_pane(self):
        self.worker("w1", seq=1, state="working", sent=self.NOW - 60)
        act, _, _ = self.run_check({"w1": {"STATUS": "gone"}}, free_gb=10.0, avail_gb=1.0)
        self.assertIn("ACTION w1 pane gone with seq 1 open: tell the owner, respawn only if the task still matters", act)
        self.assertTrue(any(l.startswith("ACTION") and "GB free: trim" in l for l in act))
        self.assertIn("WARN memory available 1.0 GB", act)

    def test_steady_state_check_does_not_rewrite_the_watch_file(self):
        self.worker("w1", seq=1, state="working", sent=self.NOW)
        data = herd.load_watch(self.root)
        data["jobs"]["777"] = {"first_seen": 1.0, "last_alive": 2.0, "role": "waiting",
                               "ticket": "9", "slug": "x", "worker": "w1", "start": "3"}
        herd.save_watch(self.root, data)
        before = herd.watch_path(self.root).read_text()
        self.assertFalse(herd.save_watch(self.root, herd.load_watch(self.root)))
        self.run_check({"w1": {"STATUS": "working"}}, FakeProcs({"777": ("3", "", None)}))
        self.assertEqual(herd.watch_path(self.root).read_text(), before)

if __name__ == "__main__":
    unittest.main()
