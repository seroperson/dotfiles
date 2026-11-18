from contextlib import closing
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

    def test_focused_idle_exact_pending_draft_is_not_recovered(self):
        self.transport.agent["focused"] = True
        self.transport.draft = "Known raw callback"
        result = self.send("Known raw callback", recover_only=True)
        self.assertEqual(result["state"], "unconfirmed")
        self.assertEqual((self.transport.prompts, self.transport.keys), ([], []))

    def test_human_draft_focus_and_blocked_ui_are_never_touched(self):
        for key, value in (("focused", True), ("agent_status", "blocked"), ("agent_status", "unknown")):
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
            herd.finish_wait(self.root, "worker", {"seq": 1, "state": "undelivered",
                                                   "report": "/tmp/report.md"}, "quiet")
            self.assertEqual(update.call_args.kwargs, {"last_wait": "quiet"})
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
            self.assertEqual(update.call_args.kwargs, {"last_wait": "stuck"})
            herd.finish_wait(self.root, "worker", {"seq": 1, "state": "working",
                                                   "report": "/tmp/report.md"}, "quiet")
            self.assertEqual(update.call_args.kwargs, {"state": "quiet"})
            herd.finish_wait(self.root, "worker", {"seq": 1, "state": "undelivered",
                                                   "report": "/tmp/report.md"}, "done")
            self.assertEqual(update.call_args.kwargs, {"state": "done"})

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


if __name__ == "__main__":
    unittest.main()
