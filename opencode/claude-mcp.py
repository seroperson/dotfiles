#!/usr/bin/env python3
# Claude Code's MCP servers merged into OPENCODE_CONFIG_CONTENT, with the sources, precedence and approvals of pi/extensions/claude-mcp.ts
import json
import os
import re
import sys
from pathlib import Path


def read(path):
    try:
        data = json.loads(Path(path).read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


# a subdirectory holds neither .mcp.json nor .claude, and a linked worktree belongs to its main checkout
def project_root(cwd):
    current = cwd
    while current != Path.home() and current != current.parent:
        git = current / ".git"
        if git.is_file():
            match = re.search(r"^gitdir: (.+)$", git.read_text(), re.M)
            gitdir = current / match[1] if match else None
            if gitdir and gitdir.parent.name == "worktrees" and gitdir.parent.parent.name == ".git":
                return gitdir.parent.parent.parent.resolve()
            return current
        if git.exists():
            return current
        current = current.parent
    return cwd


def opencode(spec):
    if "url" in spec:
        server = {"type": "remote", "url": spec["url"]}
        if spec.get("headers"):
            server["headers"] = spec["headers"]
        return server
    server = {"type": "local", "command": [spec["command"], *spec.get("args", [])]}
    if spec.get("env"):
        server["environment"] = spec["env"]
    return server


def main():
    cwd = Path(sys.argv[1]).resolve()
    root = project_root(cwd)
    home = Path.home()
    claude = read(home / ".claude.json")
    projects = claude.get("projects") or {}
    # Claude Code keys projects by the directory it was launched in, which need not be the root
    local = projects.get(str(cwd)) or projects.get(str(root)) or {}
    settings = [
        read(home / ".claude/settings.json"),
        read(root / ".claude/settings.json"),
        read(root / ".claude/settings.local.json"),
        local,
    ]

    def listed(key):
        return {name for s in settings if isinstance(s.get(key), list) for name in s[key]}

    approve_all = any(s.get("enableAllProjectMcpServers") is True for s in settings)
    approved, rejected, disabled = listed("enabledMcpjsonServers"), listed("disabledMcpjsonServers"), listed("disabledMcpServers")
    project = read(root / ".mcp.json").get("mcpServers") or {}
    ok = {n: s for n, s in project.items() if n not in rejected and (approve_all or n in approved)}
    user, own = claude.get("mcpServers") or {}, local.get("mcpServers") or {}
    pending = project.keys() - ok.keys()
    # a cloned repo's .mcp.json must not start commands Claude Code was never allowed to run
    off = disabled | (pending - user.keys() - own.keys())
    servers = {**{n: project[n] for n in pending}, **user, **ok, **own}
    if os.environ.get("BROWSER_MCP") == "1":
        servers.update(read(Path(__file__).resolve().parents[1] / "claude/mcp-browser.json").get("mcpServers") or {})
    if not servers:
        return 1

    config = json.loads(os.environ.get("OPENCODE_CONFIG_CONTENT") or "{}")
    target = config.setdefault("mcp", {}).setdefault("servers", {})
    for name, spec in servers.items():
        target[name] = opencode(spec)
        if name in off:
            target[name]["disabled"] = True
    print(json.dumps(config))
    return 0


if __name__ == "__main__":
    sys.exit(main())
