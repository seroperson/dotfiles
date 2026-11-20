import importlib.util
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest


HOOKS = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("codex_edit_guard", HOOKS / "codex-edit-guard.py")
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)


class PatchTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def parse(self, body):
        return list(adapter.patch_files(f"*** Begin Patch\n{body}*** End Patch\n", self.root))

    def test_add_and_delete_files(self):
        result = self.parse("*** Delete File: gone.ts\n*** Add File: new.ts\n+const value = 1;\n")
        self.assertEqual(result, [({"file_path": str(self.root / "new.ts"), "content": "const value = 1;\n"}, "const value = 1;\n")])

    def test_context_and_removed_lines_are_excluded_from_added_text(self):
        (self.root / "a.ts").write_text("head\nold\ntail\n")
        [(tool_input, added)] = self.parse("*** Update File: a.ts\n@@\n head\n-old\n+new\n tail\n")
        self.assertEqual(tool_input["content"], "head\nnew\ntail\n")
        self.assertEqual(added, "new")

    def test_hunks_apply_in_order_and_anchors_skip_earlier_matches(self):
        (self.root / "a.ts").write_text("same\nkeep\nmarker\nsame\ntail\n")
        [(tool_input, added)] = self.parse("*** Update File: a.ts\n@@ marker\n-same\n+second\n@@\n-tail\n+end\n")
        self.assertEqual(tool_input["content"], "same\nkeep\nmarker\nsecond\nend\n")
        self.assertEqual(added, "second\nend")

    def test_end_of_file_selects_the_final_match(self):
        (self.root / "a.ts").write_text("same\nkeep\nsame\n")
        [(tool_input, added)] = self.parse("*** Update File: a.ts\n@@\n-same\n+last\n*** End of File\n")
        self.assertEqual(tool_input["content"], "same\nkeep\nlast\n")
        self.assertEqual(added, "last")

    def test_context_whitespace_fallback(self):
        (self.root / "a.ts").write_text("    old  \n")
        [(tool_input, _)] = self.parse("*** Update File: a.ts\n@@\n-old\n+new\n")
        self.assertEqual(tool_input["content"], "new\n")

    def test_move_retains_source_for_comparison(self):
        (self.root / "old.ts").write_text("old\n")
        [(tool_input, added)] = self.parse("*** Update File: old.ts\n*** Move to: new.ts\n@@\n-old\n+new\n")
        self.assertEqual(tool_input, {"file_path": str(self.root / "new.ts"), "source_path": str(self.root / "old.ts"), "content": "new\n"})
        self.assertEqual(added, "new")

    def test_invalid_patch_and_missing_context_fail(self):
        (self.root / "a.ts").write_text("original\n")
        for patch in ["bad", "*** Begin Patch\n*** Update File: a.ts\n@@\n-absent\n+new\n*** End Patch"]:
            with self.subTest(patch=patch), self.assertRaises(ValueError):
                list(adapter.patch_files(patch, self.root))

    def test_comment_guard_denies_patch_additions(self):
        result = self.fire("*** Add File: new.ts\n+// Constraint.\n+const value = 1;\n")
        output = json.loads(result.stdout)["hookSpecificOutput"]
        self.assertEqual(result.returncode, 0)
        self.assertEqual(output["permissionDecision"], "deny")
        self.assertIn("trailing-period", output["permissionDecisionReason"])
        self.assertFalse((self.root / "new.ts").exists())

    def test_unchanged_comment_on_a_moved_file_is_allowed(self):
        (self.root / "old.ts").write_text("// Legacy.\nconst value = 1;\n")
        result = self.fire("*** Update File: old.ts\n*** Move to: new.ts\n@@\n // Legacy.\n-const value = 1;\n+const value = 2;\n")
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))

    def test_updates_ignore_legacy_comment_density_but_reject_new_style_violations(self):
        (self.root / "old.ts").write_text("// ====== legacy\n" + "// Legacy\n" * 12 + "const value = 1;\n")
        result = self.fire("*** Update File: old.ts\n@@\n-const value = 1;\n+const value = 2;\n")
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))
        result = self.fire("*** Update File: old.ts\n@@\n-const value = 1;\n+const value = 2;\n+// New constraint.\n+const next = 3;\n")
        output = json.loads(result.stdout)["hookSpecificOutput"]
        self.assertEqual(output["permissionDecision"], "deny")
        self.assertIn("trailing-period", output["permissionDecisionReason"])

    def fire(self, body):
        payload = {"cwd": str(self.root), "tool_name": "apply_patch", "tool_input": {"command": f"*** Begin Patch\n{body}*** End Patch\n"}}
        return subprocess.run(["python3", str(HOOKS / "codex-edit-guard.py")], input=json.dumps(payload), text=True, capture_output=True, timeout=15)


class DestructiveGuardTests(unittest.TestCase):
    def fire(self, command):
        payload = {"tool_name": "Bash", "tool_input": {"command": command}}
        return subprocess.run([str(HOOKS / "dcg-guard.sh")], input=json.dumps(payload), text=True, capture_output=True, timeout=15)

    def test_wrapped_destructive_commands_are_denied_with_stderr(self):
        for command in [
            "git reset --hard", "rtk git reset --hard", "rtk proxy git reset --hard",
            "rtk bypass git reset --hard", "true && rtk git reset --hard",
            "rtk -vv --skip-env git reset --hard", "/usr/bin/rtk git reset --hard",
            "rtk bypass rtk git reset --hard", "env A=1 rtk git reset --hard",
            'rtk run -c "git reset --hard"', 'rtk summary --shell bash "git reset --hard"',
            'bash -c "rtk git reset --hard"',
        ]:
            with self.subTest(command=command):
                result = self.fire(command)
                self.assertEqual(result.returncode, 2)
                self.assertIn("core.git:reset-hard", result.stderr)
                self.assertEqual(json.loads(result.stdout)["hookSpecificOutput"]["permissionDecision"], "deny")

    def test_wsl_vhdx_rewrites_are_denied(self):
        for command in [
            "wsl.exe --manage archlinux --resize 500GB",
            "/mnt/c/Windows/System32/wsl.exe --manage archlinux -s true --allow-unsafe",
            'powershell.exe -Command "wsl --manage archlinux --set-sparse false"',
            'cmd.exe /c "wsl --manage archlinux --move D:\\WSL\\new"',
        ]:
            with self.subTest(command=command):
                result = self.fire(command)
                self.assertEqual(result.returncode, 2)
                self.assertIn("local.wsl:manage-vhdx", result.stderr)
        for command in ["wsl.exe -l -v", "wsl.exe --shutdown", "wsl --manage archlinux --set-default-user seroperson"]:
            with self.subTest(command=command):
                self.assertEqual(self.fire(command).returncode, 0)

    def test_safe_commands_and_quoted_examples_are_allowed(self):
        for command in ["git status --short", "rtk git status --short", "rtk bypass git log -1", 'printf "%s" "rtk git reset --hard"', "python3 - <<'PY'\nexample = 'rtk git reset --hard'\nprint(example)\nPY"]:
            with self.subTest(command=command):
                result = self.fire(command)
                self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))

    def test_missing_verdict_and_crash_after_allow_fail_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "dcg"
            env = {**os.environ, "HOME": tmp, "PATH": tmp + os.pathsep + os.environ["PATH"]}
            for body in ["exit 0\n", "printf '%s\\n' '{\"decision\":\"allow\"}'\nexit 99\n"]:
                with self.subTest(body=body):
                    binary.write_text("#!/bin/sh\n" + body)
                    binary.chmod(0o755)
                    result = subprocess.run([str(HOOKS / "dcg-guard.sh")], input=json.dumps({"tool_name": "Bash", "tool_input": {"command": "git status --short"}}), text=True, capture_output=True, timeout=15, env=env)
                    self.assertEqual(result.returncode, 2)
                    self.assertIn("dcg-guard:", result.stderr)
                    self.assertEqual(json.loads(result.stdout)["hookSpecificOutput"]["permissionDecision"], "deny")


class RegistrationTests(unittest.TestCase):
    def test_directory_guard_is_reached_by_each_harness(self):
        root = HOOKS.parents[1]
        for name, path in [("claude", root / "claude/settings.json"), ("codex", root / "codex/hooks.json")]:
            with self.subTest(agent=name):
                config = json.loads(path.read_text())
                commands = [hook["command"] for group in config["hooks"]["PreToolUse"] if group["matcher"] == "Bash" for hook in group["hooks"]]
                self.assertIn("/home/seroperson/.claude/hooks/dcg-guard.sh", commands)
        zcode = json.loads((root / "zcode/config.json").read_text())
        commands = [hook["command"] for group in zcode["hooks"]["events"]["PreToolUse"] for hook in group["hooks"]]
        self.assertIn('bash "$HOME/.claude/hooks/no-cd-prefix.sh"', commands)
        for script in [HOOKS / "dcg-guard.sh", root / "hermes/agent-hooks/dcg-guard.sh"]:
            with self.subTest(script=script):
                self.assertIn("no-cd-prefix.sh", script.read_text())

    def test_shared_guard_rejects_redundant_prefix_and_preserves_necessary_cd(self):
        with tempfile.TemporaryDirectory() as cwd:
            for command, expected in [(f"cd {cwd} && pwd", 2), ("cd / && pwd", 0)]:
                with self.subTest(command=command):
                    payload = {"cwd": cwd, "tool_name": "Bash", "tool_input": {"command": command}}
                    result = subprocess.run([str(HOOKS / "dcg-guard.sh")], input=json.dumps(payload), text=True, capture_output=True, timeout=15)
                    self.assertEqual(result.returncode, expected)
                    if expected:
                        self.assertIn("execution directory", result.stderr)

    def test_hermes_uses_native_workdir_without_trusting_launch_cwd(self):
        script = HOOKS.parents[1] / "hermes/agent-hooks/dcg-guard.sh"
        for inputs, expected in [
            ({"command": "cd /launch && pwd"}, 2),
            ({"command": "cd /other && pwd"}, 2),
            ({"command": "pwd", "workdir": "/other"}, 0),
            ({"command": "(cd /other && pwd)"}, 0),
        ]:
            with self.subTest(inputs=inputs):
                payload = {"cwd": "/launch", "tool_name": "terminal", "tool_input": inputs}
                result = subprocess.run([str(script)], input=json.dumps(payload), text=True, capture_output=True, timeout=15)
                self.assertEqual(result.returncode, expected)
                if expected:
                    self.assertIn("cwd/workdir", result.stderr)

    def test_codex_rtk_registration_uses_the_passthrough_wrapper(self):
        config = json.loads((HOOKS.parents[1] / "codex/hooks.json").read_text())
        hooks = config["hooks"]["PreToolUse"][0]["hooks"]
        self.assertEqual(hooks[0]["command"], "/home/seroperson/.claude/hooks/rtk-codex-hook.sh")

    def test_codex_rtk_wrapper_passes_verdict_and_drops_garbage(self):
        config = json.loads((HOOKS.parents[1] / "codex/hooks.json").read_text())
        command = shlex.split(config["hooks"]["PreToolUse"][0]["hooks"][0]["command"])
        payload = json.dumps({
            "session_id": "s1", "transcript_path": "/tmp/rollout.jsonl", "cwd": "/tmp",
            "hook_event_name": "PreToolUse", "tool_name": "Bash",
            "tool_input": {"command": "git status --short"},
        })
        verdict = {"hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecisionReason": "RTK auto-rewrite",
            "updatedInput": {"command": "rtk git status --short"},
            "permissionDecision": "allow",
        }}
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            stub = home / ".nix-profile" / "bin"
            stub.mkdir(parents=True)
            env = {**os.environ, "HOME": str(home)}
            approve = dict(verdict, permissionDecision="approve")
            flat = {"permissionDecision": "allow",
                    "permissionDecisionReason": "RTK auto-rewrite",
                    "updatedInput": {"command": "rtk git status --short"}}
            expected_flat = {"hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "allow",
                "permissionDecisionReason": "RTK auto-rewrite",
                "updatedInput": flat["updatedInput"],
            }}
            missing_allow = {"hookSpecificOutput": {
                key: value for key, value in verdict["hookSpecificOutput"].items()
                if key != "permissionDecision"
            }}
            for body, expected in [
                (f"#!/bin/sh\nprintf '%s' '{json.dumps(verdict)}'\n", verdict),
                (f"#!/bin/sh\nprintf '%s' '{json.dumps(missing_allow)}'\n", verdict),
                ("#!/bin/sh\nexit 0\n", None),
                ("#!/bin/sh\necho 'rtk: database is locked'\n", None),
                # a legacy top-level decision beside a valid nested verdict is
                # ignored by parse_pre_tool_use, so passthrough stays correct
                (f"#!/bin/sh\nprintf '%s' '{json.dumps(approve)}'\n", approve),
                # nixpkgs rtk emits this flat shape for some payloads; codex
                # rejects it as invalid JSON, so it must arrive rewrapped
                (f"#!/bin/sh\nprintf '%s' '{json.dumps(flat)}'\n", expected_flat),
            ]:
                with self.subTest(want=bool(expected)):
                    stub.joinpath("rtk").write_text(body)
                    stub.joinpath("rtk").chmod(0o755)
                    result = subprocess.run(command, input=payload, text=True, capture_output=True, timeout=15, env=env)
                    self.assertEqual(result.returncode, 0)
                    if expected is None:
                        self.assertEqual(result.stdout, "")
                    else:
                        self.assertEqual(json.loads(result.stdout), expected)

    def test_codex_registers_background_and_patch_guards(self):
        config = json.loads((HOOKS.parents[1] / "codex/hooks.json").read_text())
        shell, edits = config["hooks"]["PreToolUse"]
        self.assertIn("/home/seroperson/.claude/hooks/bg-chain-guard.sh", [h["command"] for h in shell["hooks"]])
        self.assertEqual(edits["matcher"], "Edit|Write|apply_patch")
        self.assertEqual(edits["hooks"][0]["command"], "python3 /home/seroperson/.claude/hooks/codex-edit-guard.py")


if __name__ == "__main__":
    unittest.main()
