import { execFile } from "node:child_process";
import { basename, join } from "node:path";
import { homedir } from "node:os";

export const HOOKS = join(homedir(), ".claude", "hooks");

export type Guard = { argv: string[]; timeout: number; failClosed?: boolean };
export type Tool = "bash" | "edit" | "write";
type Input = Record<string, unknown>;

export function run(argv: string[], stdin: string, cwd: string, timeout: number) {
	return new Promise<{ ok: boolean; stdout: string; error?: string }>((done) => {
		const child = execFile(argv[0], argv.slice(1), { cwd, timeout }, (error, stdout) =>
			done({ ok: !error, stdout: String(stdout), error: error?.message }),
		);
		// a guard that exits before reading stdin raises EPIPE, which would escape this promise
		child.stdin?.on("error", () => {});
		child.stdin?.end(stdin);
	});
}

export async function denyReason(entry: Guard, payload: object, cwd: string) {
	const script = basename(entry.argv.find((part) => /\.(sh|ts|py)$/.test(part)) ?? entry.argv[0]);
	const { ok, stdout, error } = await run(entry.argv, JSON.stringify(payload), cwd, entry.timeout);
	if (ok && !stdout.trim()) return undefined;
	try {
		const hook = JSON.parse(stdout)?.hookSpecificOutput;
		if (hook?.permissionDecision === "deny") return String(hook.permissionDecisionReason ?? `${script} blocked the call`);
	} catch {}
	return entry.failClosed ? `${script} gave no usable verdict${error ? `: ${error}` : ""}` : undefined;
}

// dcg fails closed, the rest fail open; --native-dir asks no-cd-prefix.sh for the stricter verdict of a harness with its own directory control
export const shellGuards = (nativeDirectory: boolean): Guard[] => [
	{ argv: [join(HOOKS, "dcg-guard.sh"), ...(nativeDirectory ? ["--native-dir"] : [])], timeout: 10_000, failClosed: true },
	{ argv: [join(HOOKS, "no-sleep.sh")], timeout: 5_000 },
	{ argv: [join(HOOKS, "no-path-flake.sh")], timeout: 5_000 },
	{ argv: [join(HOOKS, "bg-chain-guard.sh")], timeout: 5_000 },
];

const editGuards: Guard[] = [
	{ argv: ["bun", join(HOOKS, "comment-guard.ts")], timeout: 5_000 },
	{ argv: [join(HOOKS, "no-path-flake.sh")], timeout: 5_000 },
];

const toolName = { bash: "Bash", edit: "Edit", write: "Write" } as const;

export async function guard(tool: Tool, input: Input, cwd: string, nativeDirectory: boolean) {
	const command = typeof input.command === "string" ? input.command : "";
	if (tool === "bash" && !command.trim()) return {};
	const guards = tool === "bash" ? shellGuards(nativeDirectory) : editGuards;
	// dcg skips an event that names no shell tool
	// a relative cwd in the input was already folded into cwd, a second join would hide a redundant cd prefix from no-cd-prefix.sh
	const tool_input = tool === "bash" ? { command } : input;
	const reasons = await Promise.all(guards.map((entry) => denyReason(entry, { tool_name: toolName[tool], tool_input, cwd }, cwd)));
	const reason = reasons.find(Boolean);
	if (reason) return { reason };
	// rtk's resolver stops at the first newline, so multi-line scripts pass through like in the Claude hook
	if (tool !== "bash" || command.includes("\n")) return {};
	const { ok, stdout } = await run(["rtk", "hook", "check", command], "", cwd, 2_000);
	return ok && stdout.trim() ? { command: stdout.trim() } : {};
}

export async function peak(provider: string, baseUrl: string, model: string, cwd = process.cwd()) {
	const { ok, stdout } = await run([join(HOOKS, "peak-guard.sh"), provider, baseUrl, model], "", cwd, 5_000);
	return ok ? stdout.trim() || undefined : undefined;
}
