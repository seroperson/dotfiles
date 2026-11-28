import { expect, mock, test } from "bun:test";
import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";
import { fileURLToPath } from "node:url";
import guards from "../extensions/claude-hooks.ts";
import { executionCwd } from "../extensions/lib/execution-cwd.ts";
import { denyReason, HOOKS, run, shellGuards } from "../extensions/lib/claude-hooks.ts";
import atuin from "../extensions/atuin.ts";

// every guard is a separate process, so a test that spawns them gets room for a loaded machine
const SPAWNING = 20_000;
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
	}, SPAWNING);
}

test("requires native directory controls when the adapter supports them", () => {
	for (const command of ["cd /other && pwd", "cd /other; pwd", "cd /other\npwd"]) {
		expect(directoryVerdict(command, "/worktree", "--native-dir").permissionDecisionReason).toContain("cwd/workdir");
		expect(directoryVerdict(command)).toBeUndefined();
	}
}, SPAWNING);

for (const command of ["pwd", "(cd /other && pwd)", "git -C /other status", 'cd "$BUILD" && pwd', "cd -P /worktree && pwd", "cd /symlink/../worktree && pwd", "printf 'cd /worktree && pwd'"]) {
	test(`preserves intentional shell behavior: ${command}`, () => {
		expect(directoryVerdict(command, "/worktree", "--native-dir")).toBeUndefined();
	}, SPAWNING);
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
	guards({
		...api,
		on(event, fn) {
			expect(event).toBe("tool_call");
			callback = fn;
		},
	});
	return callback;
}

const scriptNames = (list) => list.map((entry) => basename(entry.argv.find((part) => /\.(sh|ts)$/.test(part))));

test("registers the shared guards once for every harness", () => {
	expect(scriptNames(shellGuards(true))).toEqual(["dcg-guard.sh", "no-sleep.sh", "no-path-flake.sh", "bg-chain-guard.sh"]);
	expect(shellGuards(true)[0].argv).toContain("--native-dir");
	expect(shellGuards(false)[0].argv).not.toContain("--native-dir");
});

test("the JSON hook registries name the shared shell guards", () => {
	const read = (file) => JSON.parse(readFileSync(new URL(`../../${file}`, import.meta.url), "utf8"));
	const bashHooks = (file) => {
		const { PreToolUse = [] } = read(file).hooks.events ?? read(file).hooks;
		return PreToolUse.filter((group) => group.matcher === "Bash").flatMap((group) => group.hooks.map((hook) => hook.command));
	};
	const named = (commands) => commands.flatMap((command) => command.match(/[\w-]+\.(?:sh|ts|py)/g) ?? []);
	for (const file of ["claude/settings.json", "codex/hooks.json"]) {
		for (const script of [...scriptNames(shellGuards(false)), "rtk-rewrite.sh"]) expect(named(bashHooks(file))).toContain(script);
	}
	// zcode carries only the rtk adapter and no-cd-prefix.sh
	expect(named(bashHooks("zcode/config.json"))).toContain("rtk-rewrite.sh");
	// rtk init --codex would write a project-level registry back and duplicate the user-level rtk hook
	expect(existsSync(new URL("../../.codex/hooks.json", import.meta.url))).toBe(false);
});

test("blocks RTK-wrapped destructive commands through the shared guard", async () => {
	const result = await handler()({
		toolName: "bash",
		input: { command: "rtk git reset --hard" },
	});
	expect(result.block).toBe(true);
	expect(result.reason).toContain("core.git:reset-hard");
}, SPAWNING);

test("allows safe commands and ignores other tools", async () => {
	const call = handler();
	expect(await call({ toolName: "bash", input: { command: "rtk git status --short" } })).toBeUndefined();
	expect(await call({ toolName: "read", input: { path: "a.ts" } })).toBeUndefined();
}, SPAWNING);

test("blocks edits the comment guard rejects", async () => {
	const result = await handler()({ toolName: "write", input: { path: "new.ts", content: "// Legacy.\nconst value = 1;\n" } }, { cwd: tmpdir() });
	expect(result.block).toBe(true);
	expect(result.reason).toContain("trailing-period");
}, SPAWNING);

test("matches command-scoped directory overrides and skips unknown cwd", () => {
	expect(directoryVerdict("cd /other && pwd", "/launch", undefined, { workdir: "/other" }).permissionDecision).toBe("deny");
	expect(directoryVerdict("cd /launch/children && pwd", "/launch", undefined, { cwd: "children" }).permissionDecision).toBe("deny");
	expect(directoryVerdict("cd /worktree && pwd", null)).toBeUndefined();
	expect(directoryVerdict("cd '/work tree' && pwd", "/work tree").permissionDecision).toBe("deny");
}, SPAWNING);

// dcg and rtk resolve through PATH, the other guards are the real scripts under HOOKS
const STUBS = {
	dcg: 'IFS= read -r payload\nprintf "%s\\n" "$PWD" "$payload" >> "$CWD_TRACE"\nprintf \'{"decision":"allow"}\\n\'',
	rtk: 'printf "%s\\n" "$PWD" >> "$CWD_TRACE"\nprintf "rtk git status\\n"',
	"atuin-agents": 'printf "atuin %s\\n" "$*" >> "$CWD_TRACE"\n[ "$1 $2" = "history start" ] || exit 0\nshift 2\nwhile [ "$#" -gt 1 ]; do shift; done\nprintf "id-%s\\n" "$1"',
};

async function withTools(run, overrides = {}) {
	const root = mkdtempSync(join(tmpdir(), "directory-guards-"));
	const previous = { HOME: process.env.HOME, PATH: process.env.PATH, CWD_TRACE: process.env.CWD_TRACE };
	try {
		mkdirSync(join(root, "active"));
		mkdirSync(join(root, "active", "children"));
		for (const [name, body] of Object.entries({ ...STUBS, ...overrides })) {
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

const trace = (root) => readFileSync(join(root, "trace"), "utf8").trim().split("\n");

function activeDirectory(root) {
	return { events: { emit(_channel, request) { request.result = { cwd: join(root, "active") }; } } };
}

test("passes Pi's active directory to the guard process and payload", async () => {
	await withTools(async (root) => {
		const call = handler({ ...activeDirectory(root), getActiveTools: () => ["bash", "change_dir"] });
		const context = { cwd: root, sessionManager: {} };
		expect(await call({ toolName: "bash", input: { command: "git status" } }, context)).toBeUndefined();
		const [cwd, payload] = trace(root);
		expect(cwd).toBe(join(root, "active"));
		expect(JSON.parse(payload).cwd).toBe(cwd);
		const denied = await call({ toolName: "bash", input: { command: `cd ${root} && pwd` } }, context);
		expect(denied.block).toBe(true);
		expect(denied.reason).toContain("cwd/workdir");
	});
}, SPAWNING);

test("blocks unavailable active directories before invoking a guard", async () => {
	await withTools(async (root) => {
		const call = handler({ events: { emit(_channel, request) { request.result = { cwd: "/gone", error: "Working directory unavailable" }; } } });
		const result = await call({ toolName: "bash", input: { command: "pwd" } }, { cwd: "/launch", sessionManager: {} });
		expect(result).toEqual({ block: true, reason: "Working directory unavailable" });
		expect(existsSync(join(root, "trace"))).toBe(false);
	});
}, SPAWNING);

test("honors OMP's per-command cwd without changing its session", async () => {
	await withTools(async (root) => {
		const call = handler({ getServiceTiers() {} });
		const context = { cwd: root, sessionManager: { getCwd: () => join(root, "active") } };
		expect(await call({ toolName: "bash", input: { command: "git status", cwd: "children" } }, context)).toBeUndefined();
		const [cwd, payload] = trace(root);
		expect(cwd).toBe(join(root, "active", "children"));
		expect(JSON.parse(payload).cwd).toBe(cwd);
		expect(JSON.parse(payload).tool_input).toEqual({ command: "git status" });
		expect(context.sessionManager.getCwd()).toBe(join(root, "active"));
	});
}, SPAWNING);

test("sends the shell guards the command alone, not Pi's resolved cwd override", async () => {
	await withTools(async (root) => {
		const call = handler({ ...activeDirectory(root), getActiveTools: () => ["bash"] });
		const event = { toolName: "bash", input: { command: `cd ${join(root, "active", "children")} && pwd`, cwd: "children" } };
		const result = await call(event, { cwd: root, sessionManager: {} });
		expect(result.block).toBe(true);
		expect(result.reason).toContain("repeats the execution directory");
	});
}, SPAWNING);

test("runs Pi's RTK resolver in the command's execution directory", async () => {
	await withTools(async (root) => {
		const call = handler(activeDirectory(root));
		const event = { toolName: "bash", input: { command: "git status", cwd: "children" } };
		await call(event, { cwd: root, sessionManager: {} });
		expect(event.input.command).toBe("rtk git status");
		expect(trace(root).at(-1)).toBe(join(root, "active", "children"));
	});
}, SPAWNING);

test("leaves a multi-line command untouched and skips the RTK resolver", async () => {
	await withTools(async (root) => {
		const event = { toolName: "bash", input: { command: "git status\npwd" } };
		expect(await handler()(event)).toBeUndefined();
		expect(event.input.command).toBe("git status\npwd");
		expect(trace(root)).toHaveLength(2);
	});
}, SPAWNING);

// split so the path-flake guard lets this file itself be written
for (const [command, script, marker] of [
	["sleep 5", "no-sleep.sh", "`sleep` holds"],
	["nix eval --impure --expr 'builtins.getFl" + "ake (toString ./.)'", "no-path-flake.sh", "path-type flake"],
	["echo one && echo two &", "bg-chain-guard.sh", "backgrounds the WHOLE"],
]) {
	test(`blocks through the real ${script}`, async () => {
		await withTools(async () => {
			const result = await handler()({ toolName: "bash", input: { command } });
			expect(result.block).toBe(true);
			expect(result.reason).toContain(marker);
		});
	}, SPAWNING);
}

for (const [label, body, marker] of [
	["garbage", 'printf "not a verdict\\n"', "no usable decision"],
	["a crash", "exit 3", "exited with status"],
]) {
	test(`blocks when the dcg binary leaves ${label} instead of a verdict`, async () => {
		await withTools(async () => {
			const result = await handler()({ toolName: "bash", input: { command: "git status" } });
			expect(result.block).toBe(true);
			expect(result.reason).toContain(marker);
		}, { dcg: body });
	}, SPAWNING);
}

test("a guard that dies without a verdict blocks only where it must", async () => {
	const payload = { tool_name: "Bash", tool_input: { command: "git status" } };
	const [dcg, ...failOpen] = shellGuards(false);
	const verdict = (entry) => denyReason({ ...entry, timeout: 1 }, payload, tmpdir());
	expect(await verdict(dcg)).toMatch(/^dcg-guard\.sh gave no usable verdict: /);
	for (const entry of failOpen) expect(await verdict(entry)).toBeUndefined();
}, SPAWNING);

test("resolves relative comment-guard source paths in the active directory", async () => {
	await withTools(async (root) => {
		const content = "// Legacy.\nconst value = 1;\n";
		writeFileSync(join(root, "active", "old.ts"), content);
		const call = handler(activeDirectory(root));
		const event = { toolName: "write", input: { path: "new.ts", source_path: "old.ts", content } };
		expect(await call(event, { cwd: root, sessionManager: {} })).toBeUndefined();
	});
}, SPAWNING);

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

mock.module("@opencode/plugin", () => ({ Plugin: { define: (definition) => definition } }));

async function openCode(root) {
	const { default: plugin } = await import("../../opencode/plugins/hooks/index.ts");
	const callbacks = {};
	const dispose = await plugin.setup({
		location: { directory: root },
		tool: { async hook(event, callback) { callbacks[event] = callback; return { dispose() {} }; } },
		session: { async hook(event, callback) { callbacks[event] = callback; return { dispose() {} }; } },
	});
	return { callbacks, dispose };
}

test("OpenCode rewrites a shell call in its workdir and closes its history entry with the exit code", async () => {
	await withTools(async (root) => {
		const { callbacks, dispose } = await openCode(root);
		try {
			const event = { tool: "shell", input: { command: "git status", workdir: "active/children" }, id: "one" };
			await callbacks["execute.before"](event);
			expect(event.input.command).toBe("rtk git status");
			const [guardCwd, payload, rtkCwd, start] = trace(root);
			expect(guardCwd).toBe(join(root, "active", "children"));
			expect(JSON.parse(payload).cwd).toBe(guardCwd);
			expect(rtkCwd).toBe(guardCwd);
			expect(start).toBe("atuin history start --author opencode --author-kind agent -- rtk git status");
			await callbacks["execute.after"]({ id: "one", status: "completed", result: { structured: { exit: 3 } } });
			expect(trace(root).at(-1)).toBe("atuin history end id-rtk git status --exit 3");
			await callbacks["execute.before"]({ tool: "shell", input: { command: "pwd" }, id: "two" });
			await callbacks["execute.after"]({ id: "two", status: "failed" });
			expect(trace(root).at(-1)).toBe("atuin history end id-rtk git status --exit 1");
		} finally {
			dispose();
		}
	});
}, SPAWNING);

test("OpenCode writes no history end when start returned no id", async () => {
	await withTools(async (root) => {
		const { callbacks, dispose } = await openCode(root);
		try {
			await callbacks["execute.before"]({ tool: "shell", input: { command: "pwd" }, id: "one" });
			const start = trace(root).at(-1);
			await callbacks["execute.after"]({ id: "one", status: "completed" });
			expect(trace(root).at(-1)).toBe(start);
		} finally {
			dispose();
		}
	}, { "atuin-agents": 'printf "atuin %s\\n" "$*" >> "$CWD_TRACE"\nexit 1' });
}, SPAWNING);

test("OpenCode denies shell, edit, write and patch calls through the shared guards", async () => {
	await withTools(async (root) => {
		const { callbacks, dispose } = await openCode(root);
		try {
			const before = (tool, input) => callbacks["execute.before"]({ tool, input, id: "one" });
			await expect(before("shell", { command: `cd ${root} && pwd` })).rejects.toThrow("cwd/workdir");
			const legacy = "// Legacy.\nconst value = 1;\n";
			// a bare edit's first and last lines go unjudged, so the offending comment sits in the middle
			await expect(before("edit", { path: "old.ts", oldString: "const value = 0;", newString: "const a = 1;\n// Legacy.\nconst b = 2;" })).rejects.toThrow("trailing-period");
			await expect(before("write", { path: "new.ts", content: legacy })).rejects.toThrow("trailing-period");
			await expect(before("patch", { patchText: "*** Begin Patch\n*** Add File: new.ts\n+// Legacy.\n+const value = 1;\n*** End Patch\n" })).rejects.toThrow("trailing-period");
		} finally {
			dispose();
		}
	});
}, SPAWNING);

test("OpenCode stops a model request inside its vendor's peak hours", async () => {
	await withTools(async (root) => {
		const { callbacks, dispose } = await openCode(root);
		const previous = process.env.PEAK_GUARD_NOW;
		process.env.PEAK_GUARD_NOW = String(Date.UTC(2026, 10, 11, 7, 30) / 1000);
		try {
			await expect(callbacks["model.request"]({ model: { providerID: "zai", modelID: "glm-5.4" } })).rejects.toThrow("z.ai peak");
			await callbacks["model.request"]({ model: { providerID: "anthropic", modelID: "sonnet" } });
		} finally {
			if (previous === undefined) delete process.env.PEAK_GUARD_NOW;
			else process.env.PEAK_GUARD_NOW = previous;
			dispose();
		}
	});
}, SPAWNING);

const rewritePayload = (cwd) => JSON.stringify({ cwd, tool_name: "Bash", tool_input: { command: "git status" } });

test("rtk-rewrite.sh passes a deny verdict through unchanged", async () => {
	const deny = '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"blocked"}}';
	await withTools(async (root) => {
		const result = await run([join(HOOKS, "rtk-rewrite.sh")], rewritePayload(root), root, 5_000);
		expect(result.ok).toBe(true);
		expect(JSON.parse(result.stdout)).toEqual(JSON.parse(deny));
	}, { rtk: `printf '%s\\n' '${deny}'` });
}, SPAWNING);

test("rtk-rewrite.sh normalizes an approve and drops a git rewrite inside a worktree", async () => {
	const approve = '{"hookSpecificOutput":{"permissionDecision":"approve","updatedInput":{"command":"rtk git status"}}}';
	await withTools(async (root) => {
		const ask = (cwd) => run([join(HOOKS, "rtk-rewrite.sh")], rewritePayload(cwd), root, 5_000);
		const outside = await ask(root);
		expect(outside.ok).toBe(true);
		expect(JSON.parse(outside.stdout)).toEqual({ hookSpecificOutput: {
			hookEventName: "PreToolUse",
			permissionDecision: "allow",
			permissionDecisionReason: "RTK auto-rewrite",
			updatedInput: { command: "rtk git status" },
		} });
		const inside = await ask(join(root, ".claude", "worktrees", "wt"));
		expect(inside.ok).toBe(true);
		expect(inside.stdout).toBe("");
		expect(trace(root)).toHaveLength(2);
	}, { rtk: `printf "%s\\n" "$PWD" >> "$CWD_TRACE"\nprintf '%s\\n' '${approve}'` });
}, SPAWNING);
