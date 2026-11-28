import { expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import mcp from "../extensions/claude-mcp.ts";

const merge = fileURLToPath(new URL("../extensions/lib/claude-mcp.ts", import.meta.url));

function fixture() {
	const home = mkdtempSync(join(tmpdir(), "claude-mcp-"));
	const repo = join(home, "repo");
	mkdirSync(join(repo, ".git"), { recursive: true });
	mkdirSync(join(repo, "sub"));
	mkdirSync(join(home, ".dotfiles", "claude"), { recursive: true });
	copyFileSync(new URL("../../claude/mcp-browser.json", import.meta.url), join(home, ".dotfiles", "claude", "mcp-browser.json"));
	const write = (path, data) => {
		mkdirSync(join(path, ".."), { recursive: true });
		writeFileSync(path, JSON.stringify(data));
	};
	const opencode = (cwd, env = {}) => {
		const result = spawnSync("bun", [merge, "--opencode", cwd], { encoding: "utf8", env: { PATH: process.env.PATH, HOME: home, ...env } });
		expect(result.stderr).toBe("");
		return [result.status, result.stdout ? JSON.parse(result.stdout) : null];
	};
	return { home, repo, write, opencode };
}

test("approved project servers translate and keep the alias model", () => {
	const { repo, write, opencode } = fixture();
	write(join(repo, ".mcp.json"), { mcpServers: {
		tool: { type: "stdio", command: "node", args: ["mcp.js"], env: { A: "1" } },
		web: { type: "http", url: "http://127.0.0.1:1/mcp", headers: { "X-Key": "k" } },
	} });
	write(join(repo, ".claude/settings.local.json"), { enableAllProjectMcpServers: true });
	const [code, config] = opencode(join(repo, "sub"), { OPENCODE_CONFIG_CONTENT: '{"model":"m"}' });
	expect(code).toBe(0);
	expect(config).toEqual({ model: "m", mcp: { servers: {
		tool: { type: "local", command: ["node", "mcp.js"], environment: { A: "1" } },
		web: { type: "remote", url: "http://127.0.0.1:1/mcp", headers: { "X-Key": "k" } },
	} } });
});

test("unapproved and disabled servers stay off unless a trusted scope defines them", () => {
	const { home, repo, write, opencode } = fixture();
	write(join(repo, ".mcp.json"), { mcpServers: Object.fromEntries(["new", "rejected", "shadowed", "approved"].map((name) => [name, { command: name }])) });
	write(join(repo, ".claude/settings.json"), { enabledMcpjsonServers: ["approved", "rejected"], disabledMcpjsonServers: ["rejected"] });
	write(join(home, ".claude.json"), {
		mcpServers: { shadowed: { command: "user" }, muted: { command: "muted" } },
		projects: { [repo]: { disabledMcpServers: ["muted"] } },
	});
	const [, config] = opencode(repo);
	const servers = config.mcp.servers;
	expect(Object.fromEntries(Object.entries(servers).map(([name, server]) => [name, server.disabled ?? false]))).toEqual({ new: true, rejected: true, shadowed: false, approved: false, muted: true });
	expect(servers.shadowed.command).toEqual(["user"]);
});

test("local scope wins and a linked worktree reads its main checkout", () => {
	const { home, repo, write, opencode } = fixture();
	write(join(repo, ".mcp.json"), { mcpServers: { tool: { command: "project" } } });
	write(join(home, ".claude.json"), { projects: { [repo]: { enableAllProjectMcpServers: true, mcpServers: { tool: { command: "local" } } } } });
	const worktree = join(home, "wt");
	mkdirSync(worktree);
	mkdirSync(join(repo, ".git/worktrees/wt"), { recursive: true });
	writeFileSync(join(worktree, ".git"), `gitdir: ${repo}/.git/worktrees/wt\n`);
	const [, config] = opencode(worktree);
	expect(config.mcp.servers).toEqual({ tool: { type: "local", command: ["local"] } });
});

test("browser servers load only on opt-in", () => {
	const { repo, opencode } = fixture();
	expect(opencode(repo)).toEqual([1, null]);
	const [, config] = opencode(repo, { BROWSER_MCP: "1" });
	expect(Object.keys(config.mcp.servers).sort()).toEqual(["bladebro", "chrome-devtools", "vibe-annotations"]);
	expect(config.mcp.servers["vibe-annotations"].type).toBe("remote");
});

// the extension reads HOME and cwd at load, so each registration runs against the fixture
function registerPi(home, cwd, registerMcpServer) {
	const handlers = {};
	const previous = { HOME: process.env.HOME, cwd: process.cwd() };
	process.env.HOME = home;
	process.chdir(cwd);
	try {
		mcp({ registerMcpServer, on(event, handler) { handlers[event] = handler; } });
	} finally {
		process.env.HOME = previous.HOME;
		process.chdir(previous.cwd);
	}
	return handlers;
}

test("pi registers the merged servers once and lets its own mcp.json win", () => {
	const { home, repo, write } = fixture();
	write(join(repo, ".mcp.json"), { mcpServers: { tool: { command: "project" }, own: { command: "own" } } });
	write(join(repo, ".claude/settings.json"), { enableAllProjectMcpServers: true });
	write(join(home, ".pi/agent/mcp.json"), { mcpServers: { own: { command: "pi" } } });
	const registered = {};
	expect(registerPi(home, repo, (name, def) => { registered[name] = def; })).toEqual({});
	expect(registered).toEqual({ tool: { command: "project" } });
});

test("pi registers a disabled server switched off", () => {
	const { home, repo, write } = fixture();
	write(join(repo, ".mcp.json"), { mcpServers: { tool: { command: "project" } } });
	write(join(repo, ".claude/settings.json"), { enableAllProjectMcpServers: true, disabledMcpServers: ["tool"] });
	const registered = {};
	registerPi(home, repo, (name, def) => { registered[name] = def; });
	expect(registered).toEqual({ tool: { command: "project", enabled: false } });
});

test("pi reports a server it could not register once the session starts", () => {
	const { home, repo, write } = fixture();
	write(join(repo, ".mcp.json"), { mcpServers: { tool: { command: "project" } } });
	write(join(repo, ".claude/settings.json"), { enableAllProjectMcpServers: true });
	const handlers = registerPi(home, repo, () => { throw new Error("already registered"); });
	const notices = [];
	handlers.session_start({}, { ui: { notify: (message, level) => notices.push([message, level]) } });
	expect(notices).toEqual([["claude-mcp: skipped tool: already registered", "warning"]]);
});

test("pi loads the browser servers only on opt-in", () => {
	const { home, repo, write } = fixture();
	write(join(repo, ".claude/settings.json"), { enableAllProjectMcpServers: true });
	const plain = {};
	registerPi(home, repo, (name, def) => { plain[name] = def; });
	const optedIn = {};
	process.env.BROWSER_MCP = "1";
	try {
		registerPi(home, repo, (name, def) => { optedIn[name] = def; });
	} finally {
		delete process.env.BROWSER_MCP;
	}
	expect(plain).toEqual({});
	expect(Object.keys(optedIn).sort()).toEqual(["bladebro", "chrome-devtools", "vibe-annotations"]);
});
