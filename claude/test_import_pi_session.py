import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import uuid


ROOT = Path(__file__).resolve().parents[1]
IMPORTER = ROOT / "claude/import-pi-session.py"
spec = importlib.util.spec_from_file_location("session_importer", IMPORTER)
importer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(importer)
SID = "11111111-2222-3333-4444-555555555555"
STAMP = "2026-11-01T12:00:00Z"


def entry(kind, payload):
    return {"type": kind, "timestamp": STAMP, "payload": payload}


def dialogue():
    return [entry("session_meta", {"id": SID, "cwd": "/source/project"}),
            entry("response_item", {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "Continue this task"}]}),
            entry("response_item", {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "Progress so far"}]})]


class ImportFixture:
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="claudecr-test-")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.source = self.home / ".codex/sessions/2026/11/01" / f"rollout-2026-11-01T12-00-00-{SID}.jsonl"
        self.write(dialogue())

    def write(self, records):
        self.source.parent.mkdir(parents=True, exist_ok=True)
        self.source.write_text("".join(json.dumps(record) + "\n" for record in records))


class ImportTests(ImportFixture, unittest.TestCase):
    def test_canonical_messages_are_not_duplicated_by_native_item_events(self):
        records = dialogue()
        records.insert(2, entry("event_msg", {"type": "item_completed", "item": {"type": "UserMessage", "content": [{"type": "text", "text": "Continue this task"}]}}))
        records.append(entry("event_msg", {"type": "item_completed", "item": {"type": "AgentMessage", "content": [{"type": "Text", "text": "Progress so far"}]}}))
        self.write(records)
        turns, stats, summary = importer.parse_codex(self.source, False)
        self.assertEqual([(turn["role"], turn["text"]) for turn in turns], [("user", "Continue this task"), ("assistant", "Progress so far")])
        self.assertEqual(stats, {"toolCall": 0, "toolResult": 0})
        self.assertIsNone(summary)

    def test_compaction_uses_replacement_history_and_summary(self):
        records = dialogue() + [entry("compacted", {"message": "Earlier context summary", "replacement_history": [{"type": "message", "role": "user", "content": [{"type": "input_text", "text": "Kept request"}]}]}), dialogue()[-1]]
        self.write(records)
        turns, _, summary = importer.parse_codex(self.source, False)
        self.assertEqual([turn["text"] for turn in turns], ["Kept request", "Progress so far"])
        self.assertEqual(summary, "Earlier context summary")

    def test_strict_mode_keeps_tool_activity_as_text(self):
        self.write(dialogue() + [entry("response_item", {"type": "function_call", "name": "exec_command", "arguments": "example"}), entry("response_item", {"type": "function_call_output", "output": "result"})])
        compact, stats, _ = importer.parse_codex(self.source, False)
        strict, _, _ = importer.parse_codex(self.source, True)
        self.assertEqual(len(compact), 2)
        self.assertEqual(len(strict), 4)
        self.assertEqual(stats, {"toolCall": 1, "toolResult": 1})
        self.assertIn("[codex function_call]", strict[2]["text"])

    def test_event_only_rollouts_are_imported(self):
        for records in ([entry("event_msg", {"type": "user_message", "message": "Request"}), entry("event_msg", {"type": "agent_message", "message": "Answer"})], [entry("event_msg", {"type": "item_completed", "item": {"type": "UserMessage", "content": [{"type": "text", "text": "Request"}]}}), entry("event_msg", {"type": "item_completed", "item": {"type": "AgentMessage", "content": [{"type": "Text", "text": "Answer"}]}})]):
            with self.subTest(records=records):
                self.write(records)
                turns, _, _ = importer.parse_codex(self.source, False)
                self.assertEqual([(turn["role"], turn["text"]) for turn in turns], [("user", "Request"), ("assistant", "Answer")])


class AliasTests(ImportFixture, unittest.TestCase):
    def setUp(self):
        super().setUp()
        self.project = self.home / "project with spaces"
        self.project.mkdir()
        self.log = self.home / "claude-args"
        (self.home / ".claude").mkdir()
        (self.home / ".claude/import-pi-session.py").symlink_to(IMPORTER)
        text = (ROOT / "zsh/alias.zsh").read_text()
        functions = []
        for name in ("_session_resolve", "claudecr"):
            start = text.index(name + "() {")
            functions.append(text[start:text.index("\n}", start) + 2])
        self.script = self.home / "alias-test.zsh"
        self.script.write_text("\n".join(functions) + '\nclaudex() { printf "%s\\n" "$@" > "$CLAUDE_TEST_ARGS"; }\nclaudecr "$@"\n')
        self.env = {**os.environ, "HOME": str(self.home), "ZDOTDIR": str(self.home), "CODEX_HOME": str(self.home / ".codex"), "CLAUDE_TEST_ARGS": str(self.log)}

    def invoke(self, *args):
        result = subprocess.run(["zsh", "-f", str(self.script), *args], cwd=self.project, env=self.env, capture_output=True, text=True, timeout=5)
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        return self.log.read_text().splitlines()

    def imported(self, args):
        self.assertEqual(args[0], "--resume")
        uuid.UUID(args[1])
        paths = list((self.home / ".claude/projects").glob(f"*/{args[1]}.jsonl"))
        self.assertEqual(len(paths), 1)
        return [json.loads(line) for line in paths[0].read_text().splitlines()]

    def test_codex_id_prefix_and_file_path_resume_imported_claude_session(self):
        for source in (SID, SID[:12], str(self.source)):
            with self.subTest(source=source):
                rows = self.imported(self.invoke(source))
                self.assertIn("Imported from codex session:", rows[0]["message"]["content"])
                self.assertEqual(rows[1]["message"]["content"], "Continue this task")
                self.assertEqual(rows[2]["message"]["content"][0]["text"], "Progress so far")
                self.assertEqual(rows[2]["parentUuid"], rows[1]["uuid"])
                self.assertTrue(all(row["cwd"] == str(self.project) for row in rows))

    def test_custom_codex_home_and_existing_import_flags(self):
        custom = self.home / "custom codex home"
        target = custom / self.source.relative_to(self.home / ".codex")
        target.parent.mkdir(parents=True)
        self.source.rename(target)
        self.env["CODEX_HOME"] = str(custom)
        rows = self.imported(self.invoke(SID, "--mode", "strict", "--turns", "1"))
        self.assertEqual(len(rows), 2)
        self.assertIn("Import mode: strict", rows[0]["message"]["content"])
        self.assertEqual(rows[1]["type"], "assistant")

    def test_prefix_matches_the_session_id_start_not_a_later_uuid_segment(self):
        wrong = self.source.with_name("rollout-2026-11-01T12-00-01-aaaaaaaa-bbbb-cccc-dddd-11111111eeee.jsonl")
        records = dialogue()
        records[1]["payload"]["content"][0]["text"] = "Wrong session"
        wrong.write_text("".join(json.dumps(record) + "\n" for record in records))
        rows = self.imported(self.invoke(SID[:8]))
        self.assertEqual(rows[1]["message"]["content"], "Continue this task")

    def test_native_claude_resume_and_picker_are_unchanged(self):
        native = self.home / ".claude/projects/native/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee.jsonl"
        native.parent.mkdir(parents=True)
        native.write_text('{}\n')
        self.assertEqual(self.invoke(native.stem, "--model", "example"), ["--resume", native.stem, "--model", "example"])
        self.assertEqual(self.invoke(), ["--resume"])

    def test_pi_and_omp_conversion_still_work(self):
        for kind in ("pi", "omp"):
            source = self.home / f".{kind}/agent/sessions/project/2026-11-01_aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee.jsonl"
            source.parent.mkdir(parents=True)
            records = [{"type": "session", "id": "session"}, {"type": "message", "id": "user", "parentId": None, "timestamp": STAMP, "message": {"role": "user", "content": [{"type": "text", "text": "Old request"}]}}, {"type": "message", "id": "assistant", "parentId": "user", "timestamp": STAMP, "message": {"role": "assistant", "model": "example", "content": [{"type": "text", "text": "Old answer"}]}}]
            source.write_text("".join(json.dumps(record) + "\n" for record in records))
            rows = self.imported(self.invoke(str(source)))
            self.assertEqual(rows[1]["message"]["content"], "Old request")
            self.assertEqual(rows[2]["message"]["content"][0]["text"], "Old answer")

    def test_invalid_lines_do_not_break_codex_detection(self):
        self.source.write_text('invalid json\n' + self.source.read_text())
        rows = self.imported(self.invoke(SID))
        self.assertIn("codex session", rows[0]["message"]["content"])

    def test_other_resume_helpers_do_not_silently_accept_codex(self):
        script = self.home / "resolver-only.zsh"
        script.write_text(self.script.read_text().split("\nclaudex()", 1)[0] + '\n_session_resolve "$@"\n')
        for source in (SID, str(self.source)):
            with self.subTest(source=source):
                result = subprocess.run(["zsh", "-f", str(script), source], env=self.env, capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 1)
                self.assertEqual(result.stdout, "")


def pi_session(home, kind="pi"):
    source = home / f".{kind}/agent/sessions/project/2026-11-01_aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee.jsonl"
    source.parent.mkdir(parents=True, exist_ok=True)
    records = [{"type": "session", "id": "session"},
               {"type": "message", "id": "user", "parentId": None, "timestamp": "2026-11-01T12:00:05Z", "message": {"role": "user", "content": [{"type": "text", "text": "Old request\nsecond line"}]}},
               {"type": "message", "id": "assistant", "parentId": "user", "timestamp": "2026-11-01T12:00:05Z", "message": {"role": "assistant", "model": "example", "content": [{"type": "text", "text": "Old answer"}, {"type": "text", "text": "More"}]}}]
    source.write_text("".join(json.dumps(record) + "\n" for record in records))
    return source


class OpenCodeImportTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="occr-test-")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)

    def export(self, *args):
        result = subprocess.run(["python3", str(IMPORTER), "--to", "opencode", *args], cwd=self.home, env={**os.environ, "HOME": str(self.home)}, capture_output=True, text=True, timeout=5)
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        return json.loads(result.stdout)

    def test_dialogue_becomes_an_opencode_session_in_order(self):
        session = self.export(str(pi_session(self.home)))
        messages = session["messages"]
        self.assertEqual([m["type"] for m in messages], ["user", "user", "assistant", "assistant"])
        self.assertIn("Imported from pi session:", messages[0]["text"])
        self.assertEqual(messages[3]["content"], [{"type": "text", "text": "More"}])
        self.assertEqual(messages[2]["model"], {"id": "example", "providerID": "pi"})
        ids, times = [m["id"] for m in messages], [m["time"]["created"] for m in messages]
        self.assertEqual(ids, sorted(ids))
        self.assertEqual(times, sorted(set(times)))
        self.assertEqual(times[0], 1793534405000)
        info = session["info"]
        self.assertRegex(info["id"], r"^ses_[0-9a-f]{12}[0-9A-Za-z]{14}$")
        self.assertEqual((info["title"], info["location"], "model" in info), ("pi: Old request", {"directory": str(self.home)}, False))

    def test_model_pins_the_session_and_errors_name_occr(self):
        self.assertEqual(self.export("--model", "opencode/free-model", str(pi_session(self.home, "omp")))["info"]["model"], {"id": "free-model", "providerID": "opencode"})
        result = subprocess.run(["python3", str(IMPORTER), "--to", "opencode", "missing"], env={**os.environ, "HOME": str(self.home)}, capture_output=True, text=True, timeout=5)
        self.assertEqual((result.returncode, result.stderr.strip()), (1, "occr: no pi session matches missing"))


class OccrTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="occr-test-")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        (self.home / ".claude").mkdir()
        (self.home / ".claude/import-pi-session.py").symlink_to(IMPORTER)
        text = (ROOT / "zsh/alias.zsh").read_text()
        zen = next(line for line in text.splitlines() if line.startswith("typeset -g _opencode_zen_model="))
        functions = [zen]
        for name in ("_session_resolve", "occr"):
            start = text.index(name + "() {")
            functions.append(text[start:text.index("\n}", start) + 2])
        stub = """opencode() {
\tprint -r -- "$*" >> $OCCR_LOG
\tcase $1 in
\tsession) [[ $2 == list ]] && print '[{"id":"ses_last"}]' || { cat > $OCCR_IMPORT; print "Imported session: ses_imported" } ;;
\tesac
}
"""
        self.script = self.home / "occr-test.zsh"
        self.script.write_text("\n".join(functions) + "\n" + stub + 'occr "$@"\n')
        self.log, self.imported = self.home / "calls", self.home / "import.json"
        self.env = {**os.environ, "HOME": str(self.home), "OCCR_LOG": str(self.log), "OCCR_IMPORT": str(self.imported)}

    def invoke(self, *args, code=0):
        result = subprocess.run(["zsh", "-f", str(self.script), *args], cwd=self.home, env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, code, result.stderr)
        return self.log.read_text().splitlines() if self.log.exists() else [], result.stderr

    def test_pi_and_omp_sessions_import_and_continue(self):
        pi_session(self.home)
        calls, _ = self.invoke("aaaaaaaa", "go", "on")
        self.assertEqual(calls, ["session import --standalone /dev/stdin", "--session ses_imported --prompt go on"])
        self.assertNotIn("model", json.loads(self.imported.read_text())["info"])
        self.log.unlink()
        calls, _ = self.invoke("--zen", str(pi_session(self.home, "omp")))
        self.assertEqual(calls[-1], "--session ses_imported")
        self.assertEqual(json.loads(self.imported.read_text())["info"]["model"], {"id": "glm-5.3-flash-free", "providerID": "opencode"})

    def test_zen_pins_existing_sessions_and_the_last_one(self):
        body = '{"model":{"providerID":"opencode","id":"glm-5.3-flash-free"}}'
        calls, _ = self.invoke("--zen", "ses_abc")
        self.assertEqual(calls, [f"api --standalone POST /api/session/ses_abc/model -d {body}", "--session ses_abc"])
        self.log.unlink()
        calls, _ = self.invoke("--zen")
        self.assertEqual(calls, ["session list --standalone --format json -n 1", f"api --standalone POST /api/session/ses_last/model -d {body}", "--session ses_last"])

    def test_plain_continue_and_unsupported_sources(self):
        self.assertEqual(self.invoke()[0], ["--continue"])
        claude = self.home / ".claude/projects/p/bbbbbbbb-0000-0000-0000-000000000000.jsonl"
        claude.parent.mkdir(parents=True)
        claude.write_text("{}\n")
        self.log.unlink()
        calls, stderr = self.invoke("bbbbbbbb", code=1)
        self.assertEqual((calls, stderr.strip()), ([], "occr: only OpenCode, pi and omp sessions continue in OpenCode"))


if __name__ == "__main__":
    unittest.main()
