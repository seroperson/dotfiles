import { expect, mock, test } from "bun:test";
import guard from "../extensions/dcg-guard.ts";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { executionCwd } from "../extensions/lib/execution-cwd.ts";
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import rewrite from "../extensions/rtk-rewrite.ts";
import commentGuard from "../extensions/comment-guard.ts";
import atuin from "../extensions/atuin.ts";

const directoryGuard = fileURLToPath(new URL("../../claude/hooks/no-cd-prefix.sh", import.meta.url));

function directoryVerdict(command, cwd = "/worktree", mode, input = {}) {
	const result = spawnSync("bash", [directoryGuard, ...(mode ? [mode] : [])], {
		input: JSON.stringify({ cwd, tool_input: { command, ...input } }),
		encoding: "utf8",
	});
	expect(result.status).toBe(0);
	return result.stdout.trim() ? JSON.parse(result.stdout).hookSpecificOutput : undefined;
}

for (const command of ["cd /worktree && pwd", "cd '/worktree' && pwd", 'cd "/worktree" && pwd', "cd -- /worktree && pwd", "cd /worktree/ && pwd", "cd /worktree; pwd", "cd /worktree\npwd"]) {
	test(`blocks a redundant directory prefix: ${command}`, () => {
		expect(directoryVerdict(command).permissionDecision).toBe("deny");
	});
}

test("requires native directory controls when the adapter supports them", () => {
	for (const command of ["cd /other && pwd", "cd /other; pwd", "cd /other\npwd"]) {
		expect(directoryVerdict(command, "/worktree", "--native-dir").permissionDecisionReason).toContain("cwd/workdir");
		expect(directoryVerdict(command)).toBeUndefined();
	}
});

for (const command of ["pwd", "(cd /other && pwd)", "git -C /other status", 'cd "$BUILD" && pwd', "cd -P /worktree && pwd", "cd /symlink/../worktree && pwd", "printf 'cd /worktree && pwd'"]) {
	test(`preserves intentional shell behavior: ${command}`, () => {
		expect(directoryVerdict(command, "/worktree", "--native-dir")).toBeUndefined();
	});
}

test("uses the active Pi directory and does not hide resolver errors", () => {
	const context = { cwd: "/launch", sessionManager: {} };
	const pi = { events: { emit(channel, request) {
		expect(channel).toBe("pi-change-working-dir:resolve-execution-cwd");
		expect(request.sessionManager).toBe(context.sessionManager);
		request.result = { cwd: "/worktree" };
	} } };
	expect(executionCwd(pi, context)).toBe("/worktree");
	pi.events.emit = (_channel, request) => { request.result = { cwd: "/gone", error: "Working directory unavailable" }; };
	expect(() => executionCwd(pi, context)).toThrow("Working directory unavailable");
});

test("follows OMP moves and keeps per-command overrides scoped", () => {
	const context = { cwd: "/launch", sessionManager: { getCwd: () => "/session" } };
	expect(executionCwd({}, context)).toBe("/session");
	expect(executionCwd({}, context, { cwd: "children" })).toBe("/session/children");
	expect(executionCwd({}, context, { cwd: "/other" })).toBe("/other");
	expect(executionCwd({}, context)).toBe("/session");
	expect(executionCwd({}, { cwd: "/launch" })).toBe("/launch");
});

function handler(api = {}) {
	let callback;
	guard({
		...api,
		on(event, fn) {
			expect(event).toBe("tool_call");
			callback = fn;
		},
	});
	return callback;
}

test("blocks RTK-wrapped destructive commands through the shared guard", async () => {
	const result = await handler()({
		toolName: "bash",
		input: { command: "rtk git reset --hard" },
	});
	expect(result.block).toBe(true);
	expect(result.reason).toContain("core.git:reset-hard");
});

test("allows safe commands and ignores other tools", async () => {
	const call = handler();
	expect(await call({ toolName: "bash", input: { command: "rtk git status --short" } })).toBeUndefined();
	expect(await call({ toolName: "read", input: { path: "a.ts" } })).toBeUndefined();
});

test("matches command-scoped directory overrides and skips unknown cwd", () => {
	expect(directoryVerdict("cd /other && pwd", "/launch", undefined, { workdir: "/other" }).permissionDecision).toBe("deny");
	expect(directoryVerdict("cd /launch/children && pwd", "/launch", undefined, { cwd: "children" }).permissionDecision).toBe("deny");
	expect(directoryVerdict("cd /worktree && pwd", null)).toBeUndefined();
	expect(directoryVerdict("cd '/work tree' && pwd", "/work tree").permissionDecision).toBe("deny");
});

async function withTools(run) {
	const root = mkdtempSync(join(tmpdir(), "directory-guards-"));
	const previous = { HOME: process.env.HOME, PATH: process.env.PATH, CWD_TRACE: process.env.CWD_TRACE };
	try {
		mkdirSync(join(root, "active"));
		mkdirSync(join(root, "active", "children"));
		for (const [name, body] of [
			["dcg", 'IFS= read -r payload\nprintf "%s\\n" "$PWD" "$payload" >> "$CWD_TRACE"\nprintf \'{"decision":"allow"}\\n\''],
			["rtk", 'printf "%s\\n" "$PWD" >> "$CWD_TRACE"\nprintf "rtk git status\\n"'],
			["atuin-agents", "exit 0"],
		]) {
			writeFileSync(join(root, name), `#!/bin/sh\n${body}\n`, { mode: 0o755 });
		}
		process.env.HOME = root;
		process.env.PATH = `${root}:${previous.PATH}`;
		process.env.CWD_TRACE = join(root, "trace");
		await run(root);
	} finally {
		for (const [key, value] of Object.entries(previous)) {
			if (value === undefined) delete process.env[key];
			else process.env[key] = value;
		}
		rmSync(root, { recursive: true, force: true });
	}
}

function activeDirectory(root) {
	return { events: { emit(_channel, request) { request.result = { cwd: join(root, "active") }; } } };
}

test("passes Pi's active directory to the guard process and payload", async () => {
	await withTools(async (root) => {
		const call = handler({ ...activeDirectory(root), getActiveTools: () => ["bash", "change_dir"] });
		const context = { cwd: root, sessionManager: {} };
		expect(await call({ toolName: "bash", input: { command: "git status" } }, context)).toBeUndefined();
		const [cwd, payload] = readFileSync(join(root, "trace"), "utf8").trim().split("\n");
		expect(cwd).toBe(join(root, "active"));
		expect(JSON.parse(payload).cwd).toBe(cwd);
		const denied = await call({ toolName: "bash", input: { command: `cd ${root} && pwd` } }, context);
		expect(denied.block).toBe(true);
		expect(denied.reason).toContain("cwd/workdir");
	});
});

test("blocks unavailable active directories before invoking a guard", async () => {
	const call = handler({ events: { emit(_channel, request) { request.result = { cwd: "/gone", error: "Working directory unavailable" }; } } });
	const result = await call({ toolName: "bash", input: { command: "pwd" } }, { cwd: "/launch", sessionManager: {} });
	expect(result).toEqual({ block: true, reason: "Working directory unavailable" });
});

test("honors OMP's per-command cwd without changing its session", async () => {
	await withTools(async (root) => {
		const call = handler({ getServiceTiers() {} });
		const context = { cwd: root, sessionManager: { getCwd: () => join(root, "active") } };
		expect(await call({ toolName: "bash", input: { command: "git status", cwd: "children" } }, context)).toBeUndefined();
		const [cwd, payload] = readFileSync(join(root, "trace"), "utf8").trim().split("\n");
		expect(cwd).toBe(join(root, "active", "children"));
		expect(JSON.parse(payload).cwd).toBe(cwd);
		expect(context.sessionManager.getCwd()).toBe(join(root, "active"));
	});
});

test("runs Pi's RTK resolver in the command's execution directory", async () => {
	await withTools(async (root) => {
		let call;
		rewrite({ ...activeDirectory(root), on(_event, callback) { call = callback; } });
		const event = { toolName: "bash", input: { command: "git status", cwd: "children" } };
		await call(event, { cwd: root, sessionManager: {} });
		expect(event.input.command).toBe("rtk git status");
		expect(readFileSync(join(root, "trace"), "utf8").trim()).toBe(join(root, "active", "children"));
	});
});

test("resolves relative comment-guard source paths in the active directory", async () => {
	await withTools(async (root) => {
		const content = "// Legacy.\nconst value = 1;\n";
		writeFileSync(join(root, "active", "old.ts"), content);
		let call;
		commentGuard({ ...activeDirectory(root), on(_event, callback) { call = callback; } });
		const event = { toolName: "write", input: { path: "new.ts", source_path: "old.ts", content } };
		expect(await call(event, { cwd: root, sessionManager: {} })).toBeUndefined();
	});
});

test("keeps history completion bound to its original execution directory", async () => {
	const callbacks = {};
	const calls = [];
	let cwd = "/active";
	atuin({
		events: { emit(_channel, request) { request.result = { cwd }; } },
		on(event, callback) { callbacks[event] = callback; },
		async exec(_command, args, options) { calls.push({ args, cwd: options.cwd }); return { code: 0, stdout: "history-id" }; },
	});
	await callbacks.tool_call({ toolName: "bash", toolCallId: "one", input: { command: "pwd", cwd: "children" } }, { cwd: "/launch", sessionManager: {} });
	cwd = "/moved";
	await callbacks.tool_execution_end({ toolCallId: "one", result: {}, isError: false });
	expect(calls.map((call) => call.cwd)).toEqual(["/active/children", "/active/children"]);
});

test("runs OpenCode's guards and RTK resolver in shell workdir", async () => {
	mock.module("@opencode/plugin", () => ({ Plugin: { define: (definition) => definition } }));
	const { default: plugin } = await import("../../opencode/plugins/hooks/index.ts");
	await withTools(async (root) => {
		const callbacks = {};
		const dispose = await plugin.setup({
			location: { directory: root },
			tool: { async hook(event, callback) { callbacks[event] = callback; return { dispose() {} }; } },
			session: { async hook() { return { dispose() {} }; } },
		});
		try {
			const event = { tool: "shell", input: { command: "git status", workdir: "active/children" }, id: "one" };
			await callbacks["execute.before"](event);
			expect(event.input.command).toBe("rtk git status");
			const [guardCwd, payload, rtkCwd] = readFileSync(join(root, "trace"), "utf8").trim().split("\n");
			expect(guardCwd).toBe(join(root, "active", "children"));
			expect(JSON.parse(payload).cwd).toBe(guardCwd);
			expect(rtkCwd).toBe(guardCwd);
			await expect(callbacks["execute.before"]({ tool: "shell", input: { command: `cd ${root} && pwd` } })).rejects.toThrow("cwd/workdir");
		} finally {
			dispose();
		}
	});
});
