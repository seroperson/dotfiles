import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { executionCwd } from "./lib/execution-cwd.ts";

const TIMEOUT_MS = 10000;
const GUARD = join(homedir(), ".claude", "hooks", "dcg-guard.sh");

type Verdict = { allow: boolean; reason: string };

function ask(command: string, cwd: string, nativeDirectory: boolean): Promise<Verdict> {
	return new Promise((done) => {
		const child = execFile(GUARD, nativeDirectory ? ["--native-dir"] : [], { cwd, timeout: TIMEOUT_MS }, (error, stdout) => {
			if (!error && !stdout.trim()) return done({ allow: true, reason: "" });
			try {
				const out = JSON.parse(stdout) as {
					hookSpecificOutput?: { permissionDecision?: string; permissionDecisionReason?: string };
				};
				if (out.hookSpecificOutput?.permissionDecision === "deny") {
					return done({ allow: false, reason: out.hookSpecificOutput.permissionDecisionReason ?? "dcg blocked the command" });
				}
			} catch {}
			done({
				allow: false,
				reason: `dcg gave no usable verdict${error ? `: ${error.message}` : ""}`,
			});
		});
		// a dcg that exits before reading stdin raises EPIPE, which would throw
		// past this promise instead of reaching the deny branch above
		child.stdin?.on("error", () => {});
		child.stdin?.end(JSON.stringify({ tool_name: "Bash", tool_input: { command }, cwd }));
	});
}

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event, ctx) => {
		if (event.toolName !== "bash") return undefined;
		const command = event.input.command as string;
		if (!command?.trim()) return undefined;
		try {
			const cwd = executionCwd(pi, ctx, event.input);
			const isOmp = typeof (pi as unknown as { getServiceTiers?: unknown }).getServiceTiers === "function";
			const nativeDirectory = isOmp || pi.getActiveTools?.().includes("change_dir") === true;
			const verdict = await ask(command, cwd, nativeDirectory);
			return verdict.allow ? undefined : { block: true, reason: verdict.reason };
		} catch (error) {
			return { block: true, reason: error instanceof Error ? error.message : String(error) };
		}
	});
}
