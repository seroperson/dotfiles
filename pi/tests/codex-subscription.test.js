import { expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import extension from "../../codex/subscription/pi-provider.ts";

const provider = fileURLToPath(new URL("../../codex/subscription/provider.ts", import.meta.url));

function setup(installed) {
	const agentDir = mkdtempSync(join(tmpdir(), "pi-codex-test-"));
	if (installed) {
		const pkg = join(agentDir, "npm", "node_modules", "pi-subagents");
		mkdirSync(pkg, { recursive: true });
		writeFileSync(join(pkg, "package.json"), JSON.stringify({
			exports: { "./required-child-extensions": "./registry.mjs" },
		}));
		writeFileSync(join(pkg, "registry.mjs"), `
			export const calls = [];
			export function registerRequiredChildExtensions(input) {
				calls.push(input);
				return { dispose() { calls.push("disposed"); } };
			}
		`);
	}
	const env = {
		PI_CODING_AGENT_DIR: agentDir,
		CODEX_SUBSCRIPTION_URL: "http://127.0.0.1:1",
		CODEX_SUBSCRIPTION_API_KEY: "test-key",
		CODEX_SUBSCRIPTION_MODELS: '[{"id":"test-model"}]',
	};
	const previous = Object.fromEntries(Object.keys(env).map((key) => [key, process.env[key]]));
	const handlers = {};
	const providers = [];
	try {
		Object.assign(process.env, env);
		extension({
			registerProvider: (name, options) => providers.push([name, options]),
			on: (name, handler) => { handlers[name] = handler; },
		});
	} finally {
		for (const [key, value] of Object.entries(previous)) {
			if (value === undefined) delete process.env[key];
			else process.env[key] = value;
		}
	}
	return { agentDir, handlers, providers };
}

test("registers the Codex provider extension for children of the active Pi session", async () => {
	const { agentDir, handlers, providers } = setup(true);
	try {
		expect(providers.map(([name]) => name)).toEqual(["codex-subscription"]);
		const { calls } = await import(join(agentDir, "npm/node_modules/pi-subagents/registry.mjs"));
		const start = () => handlers.session_start({}, { sessionManager: { getSessionId: () => "codex-session" } });
		const registration = { sessionId: "codex-session", extensions: [{ id: "codex-subscription", path: provider }] };
		await start();
		handlers.session_shutdown();
		await start();
		expect(calls).toEqual([registration, "disposed", registration]);
	} finally {
		rmSync(agentDir, { recursive: true, force: true });
	}
});

test("keeps standalone Codex sessions working without pi-subagents", () => {
	const { agentDir, handlers, providers } = setup(false);
	try {
		expect(providers.map(([name]) => name)).toEqual(["codex-subscription"]);
		expect(Object.keys(handlers)).toEqual([]);
	} finally {
		rmSync(agentDir, { recursive: true, force: true });
	}
});

test("keeps the Codex request prefix when a skill appears between turns", async () => {
	const cwd = mkdtempSync(join(tmpdir(), "pi-codex-prefix-"));
	const session = join(cwd, "session.jsonl");
	const model = "gpt-6.2-sol";
	const reasoning = { type: "reasoning", id: "rs_test", summary: [], encrypted_content: "test-signature" };
	const requests = [];
	const server = Bun.serve({
		hostname: "127.0.0.1",
		port: 0,
		async fetch(request) {
			const body = await request.json();
			const first = requests.length === 0;
			requests.push(body);
			const index = body.input.findIndex((item) => item.id === reasoning.id);
			const mismatch = index >= 0 && JSON.stringify(body.input.slice(0, index)) !== JSON.stringify(requests[0].input);
			const output = first ? [reasoning] : [];
			const events = output.map((item, output_index) => ({ type: "response.output_item.done", item, output_index }));
			events.push({ type: "response.completed", response: {
				id: `resp_${requests.length}`, status: "completed", output,
				input_transformations: mismatch ? [{ type: "reasoning", id: reasoning.id, action: "removed", reason: "prefix_mismatch" }] : [],
			} });
			return new Response(events.map((event) => `data: ${JSON.stringify(event)}\n\n`).join(""), {
				headers: { "content-type": "text/event-stream" },
			});
		},
	});
	try {
		const binary = process.env.PI_TEST_BINARY || join(homedir(), ".nix-profile", "bin", "pi");
		const env = {
			...process.env,
			PI_CODING_AGENT_DIR: join(cwd, "agent"),
			PI_SKIP_VERSION_CHECK: "1",
			PI_TELEMETRY: "0",
			CODEX_SUBSCRIPTION_URL: server.url.origin,
			CODEX_SUBSCRIPTION_API_KEY: "test-key",
			CODEX_SUBSCRIPTION_MODELS: JSON.stringify([{
				id: model, name: model, reasoning: true, input: ["text"],
				cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
				contextWindow: 500000, maxTokens: 32768, compat: { supportsMaxOutputTokens: false },
			}]),
		};
		const turn = async (prompt, ...args) => {
			const child = Bun.spawn([
				binary, "--no-extensions", "--no-mcp", "--tools", "read", "--no-context-files", "--no-skills",
				"--extension", provider, "--model", `codex-subscription/${model}`, "--thinking", "high",
				"--session", session, ...args, "-p", prompt,
			], { cwd, env, stdout: "ignore", stderr: "pipe" });
			const [code, stderr] = await Promise.all([child.exited, child.stderr.text()]);
			expect(code, stderr).toBe(0);
		};
		await turn("First turn");
		const skill = join(cwd, "prefix-check");
		mkdirSync(skill);
		writeFileSync(join(skill, "SKILL.md"), "---\nname: prefix-check\ndescription: A newly discovered skill\n---\nUse this skill for the test\n");
		await turn("Second turn", "--skill", skill);

		expect(requests).toHaveLength(2);
		const [first, second] = requests;
		const last = readFileSync(session, "utf8").trimEnd().split("\n").map(JSON.parse).at(-1).message;
		expect(last.diagnostics ?? []).toEqual([]);
		expect(second.input.slice(0, first.input.length)).toEqual(first.input);
		expect(second.input[first.input.length]).toEqual(reasoning);
		expect(second.input.at(-2)).toMatchObject({ role: "developer", content: expect.stringContaining("prefix-check") });
		expect(second.prompt_cache_key).toBe(first.prompt_cache_key);
	} finally {
		server.stop(true);
		rmSync(cwd, { recursive: true, force: true });
	}
});
