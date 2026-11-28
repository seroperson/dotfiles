import fcntl
import json
import os
import runpy
import select
import subprocess
import sys
import tempfile
import unittest
from argparse import Namespace
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

SKILL = Path(__file__).resolve().parent
HERD = runpy.run_path(str(SKILL / "herd"))["decide"].__globals__
REARM = HERD["rearm_decision"]


class Decisions(unittest.TestCase):
    def setUp(self):
        directory = self.enterContext(tempfile.TemporaryDirectory())
        self.root = Path(directory) / "pekingese-showdown"
        self.enterContext(patch.dict(HERD, {
            "STATE_HOME": Path(directory) / "state",
            "out": lambda data: self.messages.append(data),
            "auto_commit": lambda *_: None,
            "send_agent": lambda *_: {"agent_status": "idle"},
            "stop_watchers": lambda *_: None,
            "rearm_decision": self.rearm,
            "deliver": self.deliver,
        }))
        self.messages, self.pastes, self.arms = [], [], []
        self.lose_receipt = self.lose_rearm = False
        self.sd = HERD["state_dir"](self.root)
        self.sd.joinpath("briefs").mkdir(parents=True)
        self.sd.joinpath("reports").mkdir()
        self.draft = self.sd / "briefs/draft.md"
        self.draft.write_text("New phase")
        self.seed("worker", 4)
        self.git("init", "-q")

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(HERD["STATE_HOME"]), *args],
                                       stderr=subprocess.PIPE, text=True).strip()

    def seed(self, name, seq):
        report = self.sd / "reports" / f"{name}-{seq}.md"
        brief = self.sd / "briefs" / f"{name}-{seq}.md"
        token = "REPORT-END-123abc"
        brief.write_text(f"Old phase\n\n## Report\n\n{token}\n")
        report.write_text("Status: DONE - accepted\n\n## Changes\n\n- Updated `src/panel.py`\n"
                          f"\n## Verification\n\n- See artifact ref-42\n\n{token}\n")
        with HERD["Ledger"](self.root) as ledger:
            ledger.data["workers"][name] = {
                "state": "done", "seq": seq, "brief": str(brief), "report": str(report), "token": token,
            }

    def args(self, seq=4, dispatch=True, name="worker"):
        return Namespace(name=name, seq=seq, brief=str(self.draft) if dispatch else None,
                         reason="accepted receipt", read_only=False, allow_commit=False, force=False)

    def decide(self, *args, **kwargs):
        HERD["decide"](self.root, self.args(*args, **kwargs))

    def deliver(self, root, name, worker):
        if self.lose_receipt:
            self.lose_receipt = False
            raise HERD["Fail"]("transport interrupted")
        self.pastes.append((name, worker["seq"]))
        HERD["update"](root, name, delivery_confirmed=worker["seq"], state="working")

    def rearm(self, root, name, seq):
        self.arms.append((name, seq))
        if self.lose_rearm:
            self.lose_rearm = False
            raise HERD["Fail"]("watcher interrupted")
        return ["durable watcher"]

    def assert_pending(self):
        watch = HERD["load_watch"](self.root)
        self.assertNotIn("worker", watch["seen"])
        self.assertFalse(watch["decisions"]["worker/4"].get("done"))

    def test_transport_and_watcher_interruption_reuse_same_dispatch(self):
        self.lose_receipt = self.lose_rearm = True
        with self.assertRaisesRegex(HERD["Fail"], "transport interrupted"):
            self.decide()
        self.assert_pending()
        self.draft.write_text("Later unrelated draft")
        with self.assertRaisesRegex(HERD["Fail"], "watcher interrupted"):
            self.decide()
        self.assert_pending()
        self.decide()
        self.decide()
        self.assertEqual(self.pastes, [("worker", 5)])
        self.assertEqual(self.arms, [("worker", 5), ("worker", 5)])
        self.assertEqual(HERD["load_watch"](self.root)["seen"], {"worker": 4})
        brief = (self.sd / "briefs/worker-5.md").read_text()
        self.assertTrue(brief.startswith("New phase"))
        self.assertIn("run-worker-job worker 5 LABEL", brief)
        self.assertEqual((self.sd / "plan.md").read_text().count("herd decision worker/4"), 1)
        self.assertTrue(self.messages[-1]["replayed"])

    def test_simultaneous_identical_requests_dispatch_once(self):
        with ThreadPoolExecutor(max_workers=2) as pool:
            for result in (pool.submit(self.decide), pool.submit(self.decide)):
                result.result(timeout=5)
        self.assertEqual(self.pastes, [("worker", 5)])
        self.assertEqual(sorted(message["replayed"] for message in self.messages), [False, True])

    def test_conflict_stale_sequence_and_unfinished_report_are_rejected(self):
        self.decide(dispatch=False)
        with self.assertRaisesRegex(HERD["Fail"], "different decision"):
            self.decide()
        with self.assertRaisesRegex(HERD["Fail"], "stale sequence"):
            self.decide(seq=3)
        self.seed("other", 7)
        (self.sd / "reports/other-7.md").write_text("Status: DONE - missing marker")
        with self.assertRaisesRegex(HERD["Fail"], "valid status and end marker"):
            self.decide(seq=7, name="other", dispatch=False)

    def test_inspection_of_current_and_historical_reports(self):
        self.decide()
        current = HERD["worker"](self.root, "worker")
        self.assertEqual(current["seq"], 5)
        with self.assertRaisesRegex(HERD["Fail"], "brief or report missing"):
            HERD["inspect_report"](self.root, "worker")
        report = HERD["inspect_report"](self.root, "worker", 4)
        self.assertEqual(report["assignment"], "Old phase")
        self.assertTrue(report["complete"])
        self.assertEqual(report["changed_paths"], ["src/panel.py"])
        self.assertIn("artifact ref-42", report["evidence"])
        args = Namespace(ack=["worker", "4"], park=None, unpark=None, handled=None, live=None)
        with self.assertRaisesRegex(HERD["Fail"], "exact sequence"):
            HERD["check"](self.root, args)

    def test_same_sequence_note_requires_a_new_report(self):
        current = HERD["worker"](self.root, "worker")
        HERD["stage_note"](self.root, "worker", current, "Fresh evidence needed")
        self.assertFalse(HERD["inspect_report"](self.root, "worker")["complete"])
        with self.assertRaisesRegex(HERD["Fail"], "valid status and end marker"):
            self.decide(dispatch=False)
        report = Path(current["report"])
        mtime = report.stat().st_mtime_ns + 1_000_000_000
        os.utime(report, ns=(mtime, mtime))
        self.assertTrue(HERD["inspect_report"](self.root, "worker")["complete"])
        self.decide(dispatch=False)

    def test_managed_rearm_uses_report_and_independent_audit_units(self):
        (self.sd / "bin").mkdir()
        (self.sd / "bin/codex-report-event.py").touch()
        with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0)) as run, \
                patch.dict(HERD, {"arm_worker_wait": lambda *args: self.arms.append(args)}):
            units = REARM(self.root, "worker", 5)
        self.assertEqual(run.call_args.args[0], ["systemctl", "--user", "start", *units[:-1]])
        self.assertEqual(units, ["god-report-pekingese-showdown.path", "god-pending-pekingese-showdown.timer",
                                 "god-check-pekingese-showdown.timer", "wait:worker/5"])
        self.assertEqual(self.arms, [(self.root, "worker", 5)])

    def test_old_watcher_lock_cannot_acknowledge_after_dispatch(self):
        directory = self.sd / "watch"
        directory.mkdir()
        lockfile = directory / "worker.lock"
        popen = subprocess.Popen
        processes = []
        real_select = select.select
        child = (
            "import runpy, signal, sys; from pathlib import Path; from argparse import Namespace; "
            "m=runpy.run_path(sys.argv[1])['cmd_wait'].__globals__; "
            "m['STATE_HOME']=Path(sys.argv[2]); m['watch']=lambda *_: signal.pause(); "
            "m['cmd_wait'](Namespace(name=sys.argv[4],sequence=int(sys.argv[6]),ready_fd=int(sys.argv[8])))"
        )

        def launch(args, **kwargs):
            if args[0] != sys.executable or args[2] != "wait":
                return popen(args, **kwargs)
            proc = popen([sys.executable, "-B", "-c", child, args[1], str(HERD["STATE_HOME"]), *args[2:]],
                         **kwargs)
            processes.append(proc)
            return proc

        try:
            with patch.dict(HERD, {"rearm_decision": REARM}), patch.object(subprocess, "Popen", launch):
                with lockfile.open("w") as prior:
                    fcntl.flock(prior, fcntl.LOCK_EX)
                    prior.write(f"{os.getpid()} 4\n")
                    prior.flush()
                    with patch.object(select, "select", side_effect=lambda r, w, x, _: real_select(r, w, x, 0.2)):
                        with self.assertRaisesRegex(HERD["Fail"], "did not take its lock"):
                            self.decide()
                    self.assert_pending()
                    self.assertEqual(HERD["active_watcher"](lockfile), (os.getpid(), 4))
                self.decide()
                self.assertEqual(HERD["active_watcher"](lockfile), (processes[-1].pid, 5))
                self.assertEqual(HERD["load_watch"](self.root)["seen"], {"worker": 4})
                self.assertEqual(self.pastes, [("worker", 5)])
        finally:
            for proc in processes:
                if proc.poll() is None:
                    proc.terminate()
                proc.wait(timeout=5)

    def test_snapshot_is_scoped_and_retry_after_real_git_failure(self):
        state = HERD["STATE_HOME"]
        tracked = state / "unrelated.txt"
        tracked.write_text("base\n")
        self.git("add", "unrelated.txt")
        self.git("-c", "user.name=test", "-c", "user.email=test@test", "commit", "-qm", "base")
        original = self.git("rev-parse", "HEAD")
        tracked.write_text("user staged\n")
        self.git("add", "unrelated.txt")
        tracked.write_text("user unstaged\n")
        staged = self.git("ls-files", "--stage", "--", "unrelated.txt")
        nested = self.sd / "evidence/nested"
        nested.mkdir(parents=True)
        subprocess.run(["git", "init", "-q", str(nested)], check=True)
        artifact = nested.parent / "bulk.glb"
        with artifact.open("wb") as stream:
            stream.truncate(64 * 1024 * 1024)
        object_path = state / ".git/objects" / original[:2] / original[2:]
        raw = object_path.read_bytes()
        object_path.chmod(0o644)
        object_path.write_bytes(b"corrupt commit")
        try:
            with self.assertRaisesRegex(HERD["Fail"], "state snapshot failed"):
                self.decide()
            self.assert_pending()
            self.assertFalse(self.messages)
        finally:
            object_path.write_bytes(raw)
            object_path.chmod(0o444)
        self.decide()
        self.assertEqual(self.pastes, [("worker", 5)])
        self.assertEqual(self.git("ls-files", "--stage", "--", "unrelated.txt"), staged)
        self.assertEqual(self.git("show", "HEAD:unrelated.txt"), "base")
        self.assertEqual(tracked.read_text(), "user unstaged\n")
        self.assertEqual(self.git("ls-files", "--", "pekingese-showdown/evidence"), "")
        expected = {"plan.md", "jobwatch.json", "ledger.json", "briefs/worker-4.md",
                    "briefs/worker-5.md", "reports/worker-4.md"}
        committed = self.git("diff-tree", "--no-commit-id", "--name-only", "-r", "HEAD").splitlines()
        self.assertEqual({name.removeprefix("pekingese-showdown/") for name in committed}, expected)
        watch = json.loads(self.git("show", "HEAD:pekingese-showdown/jobwatch.json"))
        self.assertEqual(watch["seen"], {"worker": 4})
        head = self.git("rev-parse", "HEAD")
        self.assertEqual(self.messages[-1]["commit"], head)
        self.decide()
        self.assertEqual(self.git("rev-parse", "HEAD"), head)

    def test_checkpoint_interrupted_before_git_commit_is_replayed(self):
        def interrupt(*_):
            raise KeyboardInterrupt

        with patch.dict(HERD, {"snapshot_decision": interrupt}):
            with self.assertRaises(KeyboardInterrupt):
                self.decide()
        self.assertFalse(self.messages)
        self.assertEqual(self.pastes, [("worker", 5)])
        with self.assertRaisesRegex(HERD["Fail"], "pending decision"):
            HERD["require_no_decision"](self.root, "worker")
        self.decide()
        self.assertEqual(self.pastes, [("worker", 5)])
        self.assertEqual(self.messages[-1]["commit"], self.git("rev-parse", "HEAD"))
        self.assertEqual(HERD["pending_decisions"](self.root, HERD["load_watch"](self.root)), [])

    def test_partial_done_journal_commit_does_not_pass_full_checkpoint_replay(self):
        def interrupt(*_):
            raise KeyboardInterrupt

        unrelated = HERD["STATE_HOME"] / "user.txt"
        unrelated.write_text("base")
        self.git("add", "user.txt")
        identity = ("-c", "user.name=test", "-c", "user.email=test@test")
        self.git(*identity, "commit", "-qm", "base")
        unrelated.write_text("staged")
        self.git("add", "user.txt")
        staged = self.git("ls-files", "--stage", "--", "user.txt")
        unrelated.write_text("working")
        with patch.dict(HERD, {"snapshot_decision": interrupt}):
            with self.assertRaises(KeyboardInterrupt):
                self.decide()
        journal = "pekingese-showdown/jobwatch.json"
        self.git("add", "-N", "--", journal)
        self.git(*identity, "commit", "--only", "-qm", "partial journal", "--", journal)
        partial = self.git("rev-parse", "HEAD")
        self.assertEqual(self.git("ls-tree", "--name-only", "-r", partial, "pekingese-showdown"), journal)
        self.decide()
        full = self.git("rev-parse", "HEAD")
        self.assertNotEqual(full, partial)
        self.assertEqual(self.messages[-1]["commit"], full)
        record = HERD["load_watch"](self.root)["decisions"]["worker/4"]
        for path in HERD["checkpoint_paths"](record["files"]):
            self.assertEqual(HERD["checkpoint_blob"](full, path), (HERD["STATE_HOME"] / path).read_bytes())
        self.assertEqual(self.git("ls-files", "--stage", "--", "user.txt"), staged)
        self.assertEqual(self.git("show", "HEAD:user.txt"), "base")
        self.assertEqual(unrelated.read_text(), "working")
        self.assertEqual(self.pastes, [("worker", 5)])

        plan = self.sd / "plan.md"
        later = plan.read_text() + "\nLater user plan\n"
        plan.write_text(later)
        self.decide()
        self.assertEqual(self.messages[-1]["commit"], full)
        self.assertEqual(self.git("rev-parse", "HEAD"), full)
        self.assertEqual(plan.read_text(), later)

    def test_note_between_observation_and_finalization_does_not_settle(self):
        current = HERD["worker"](self.root, "worker")
        report = Path(current["report"])
        report.chmod(0o644)
        HERD["update"](self.root, "worker", state="working")
        HERD["stage_note"](self.root, "worker", current, "New evidence")
        self.assertIsNone(HERD["finish_wait"](self.root, "worker", current, "done", {}))
        self.assertEqual(HERD["worker"](self.root, "worker")["state"], "working")
        self.assertEqual(report.stat().st_mode & 0o200, 0o200)

    def test_ack_requires_exact_sequence_and_valid_status_and_terminal_note_fails(self):
        current = HERD["worker"](self.root, "worker")
        report = Path(current["report"])
        valid = report.read_text()
        report.write_text("arbitrary text\n" + current["token"] + "\n")
        args = Namespace(ack=["worker", "4"], park=None, unpark=None, handled=None, live=None)
        with self.assertRaisesRegex(HERD["Fail"], "exact sequence"):
            HERD["check"](self.root, args)
        report.write_text(valid)
        args.ack = ["worker"]
        with self.assertRaisesRegex(HERD["Fail"], "exact sequence"):
            HERD["check"](self.root, args)
        args.ack = ["worker", "4"]
        HERD["check"](self.root, args)
        with patch.dict(HERD, {"god_root": lambda: self.root, "require_god": lambda *_: None}):
            with self.assertRaisesRegex(HERD["Fail"], "send a fresh round"):
                HERD["cmd_send"](Namespace(name="worker", note=True))


class Launcher(unittest.TestCase):
    def test_launch_and_resume_argv(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            (tmp / "god").write_bytes((SKILL / "god").read_bytes())
            for kind in ("codex", "claude", "pi", "omp"):
                (tmp / f"{kind}-god").symlink_to("god")
                stub = tmp / kind
                stub.write_text('#!/bin/bash\nprintf "%s\\0" "$@"\n')
                stub.chmod(0o755)
            stub = tmp / "herd"
            stub.write_text('#!/bin/bash\ncase "$*" in "root --session") printf "exact-session";; root) printf "/repo";; prompt) printf "doctrine";; esac\n')
            stub.chmod(0o755)
            env = {k: v for k, v in os.environ.items() if k not in ("HERD_WORKER", "GOD_MODEL", "GOD_EFFORT")}
            env.update(PATH=f"{tmp}:{os.defpath}", HERDR_ENV="1")

            def launch(name, *args, **overrides):
                result = subprocess.check_output(["bash", str(tmp / f"{name}-god"), *args],
                                                 env=env | overrides)
                return result.decode().split("\0")[:-1]

            fresh = launch("codex", "-c", "option=true")
            self.assertEqual(fresh[:-1], ["--model", "gpt-6.2-sol", "-c",
                                          'model_reasoning_effort="medium"', "-c", "option=true"])
            self.assertIn("doctrine", fresh[-1])
            resume = ["resume", "--model", "gpt-6.2-sol", "-c", 'model_reasoning_effort="medium"']
            self.assertEqual(launch("codex", "--resume"), resume)
            self.assertEqual(launch("codex", "--resume", "id"), resume + ["id"])
            self.assertEqual(launch("codex", "--continue"), resume + ["--last"])
            self.assertEqual(launch("codex", "resume", "id", GOD_MODEL="gpt-6.2-astra", GOD_EFFORT="high"),
                             ["resume", "--model", "gpt-6.2-astra", "-c", 'model_reasoning_effort="high"', "id"])
            claude = launch("claude", "--resume")
            self.assertEqual(claude[:5], ["--model", "sonnet[1m]", "-n", "god-repo", "--append-system-prompt"])
            self.assertIn("doctrine", claude[5])
            self.assertEqual(claude[-2:], ["--resume", "exact-session"])
            self.assertEqual(launch("pi")[:2], ["--model", "zai/glm-5.4"])
            self.assertEqual(launch("omp")[:2], ["--model", "zai/glm-5.4:high"])


if __name__ == "__main__":
    unittest.main()
