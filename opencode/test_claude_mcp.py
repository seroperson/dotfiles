import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parent / "claude-mcp.py"


class ClaudeMcpTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.repo = self.home / "repo"
        (self.repo / ".git").mkdir(parents=True)
        (self.repo / "sub").mkdir()

    def write(self, path, data):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data))

    def bridge(self, cwd, **env):
        result = subprocess.run(["python3", str(SCRIPT), str(cwd)], capture_output=True, text=True, env={"PATH": os.environ["PATH"], "HOME": str(self.home), **env}, timeout=10)
        self.assertEqual(result.stderr, "")
        return result.returncode, json.loads(result.stdout) if result.stdout else None

    def test_approved_project_servers_translate_and_keep_the_alias_model(self):
        self.write(self.repo / ".mcp.json", {"mcpServers": {
            "tool": {"type": "stdio", "command": "node", "args": ["mcp.js"], "env": {"A": "1"}},
            "web": {"type": "http", "url": "http://127.0.0.1:1/mcp", "headers": {"X-Key": "k"}},
        }})
        self.write(self.repo / ".claude/settings.local.json", {"enableAllProjectMcpServers": True})
        code, config = self.bridge(self.repo / "sub", OPENCODE_CONFIG_CONTENT='{"model":"m"}')
        self.assertEqual(code, 0)
        self.assertEqual(config, {"model": "m", "mcp": {"servers": {
            "tool": {"type": "local", "command": ["node", "mcp.js"], "environment": {"A": "1"}},
            "web": {"type": "remote", "url": "http://127.0.0.1:1/mcp", "headers": {"X-Key": "k"}},
        }}})

    def test_unapproved_and_disabled_servers_stay_off_unless_a_trusted_scope_defines_them(self):
        self.write(self.repo / ".mcp.json", {"mcpServers": {name: {"command": name} for name in ("new", "rejected", "shadowed", "approved")}})
        self.write(self.repo / ".claude/settings.json", {"enabledMcpjsonServers": ["approved", "rejected"], "disabledMcpjsonServers": ["rejected"]})
        self.write(self.home / ".claude.json", {
            "mcpServers": {"shadowed": {"command": "user"}, "muted": {"command": "muted"}},
            "projects": {str(self.repo): {"disabledMcpServers": ["muted"]}},
        })
        _, config = self.bridge(self.repo)
        servers = config["mcp"]["servers"]
        self.assertEqual({n: s.get("disabled", False) for n, s in servers.items()}, {"new": True, "rejected": True, "shadowed": False, "approved": False, "muted": True})
        self.assertEqual(servers["shadowed"]["command"], ["user"])

    def test_local_scope_wins_and_a_linked_worktree_reads_its_main_checkout(self):
        self.write(self.repo / ".mcp.json", {"mcpServers": {"tool": {"command": "project"}}})
        self.write(self.home / ".claude.json", {"projects": {str(self.repo): {"enableAllProjectMcpServers": True, "mcpServers": {"tool": {"command": "local"}}}}})
        worktree = self.home / "wt"
        worktree.mkdir()
        (self.repo / ".git/worktrees/wt").mkdir(parents=True)
        (worktree / ".git").write_text(f"gitdir: {self.repo}/.git/worktrees/wt\n")
        _, config = self.bridge(worktree)
        self.assertEqual(config["mcp"]["servers"], {"tool": {"type": "local", "command": ["local"]}})

    def test_browser_servers_load_only_on_opt_in(self):
        self.assertEqual(self.bridge(self.repo), (1, None))
        _, config = self.bridge(self.repo, BROWSER_MCP="1")
        self.assertEqual(sorted(config["mcp"]["servers"]), ["chrome-devtools", "vibe-annotations"])
        self.assertEqual(config["mcp"]["servers"]["vibe-annotations"]["type"], "remote")


if __name__ == "__main__":
    unittest.main()
