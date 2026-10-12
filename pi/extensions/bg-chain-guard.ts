/**
 * Blocks backgrounding a bare && / || chain (`A && B &` backgrounds the whole
 * list - the tool returns before the launch runs and the chain dies with the
 * shell). Claude Code runs claude/hooks/bg-chain-guard.sh as a PreToolUse
 * command hook; pi has no hook mechanism, so this feeds the same script over
 * stdin and turns its verdict into a tool_call block. The pattern lives in
 * that one file, so the two agents cannot drift. Missing or slow = run.
 */

import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const GUARD = join(homedir(), ".claude", "hooks", "bg-chain-guard.sh");
const TIMEOUT_MS = 5000;

function ask(command: string): Promise<string | undefined> {
	return new Promise((done) => {
		const child = execFile(GUARD, { timeout: TIMEOUT_MS }, (error, stdout) => {
			if (error || !stdout.trim()) return done(undefined);
			try {
				const out = JSON.parse(stdout) as {
					hookSpecificOutput?: { permissionDecisionReason?: string };
				};
				done(out.hookSpecificOutput?.permissionDecisionReason);
			} catch {
				done(undefined);
			}
		});
		child.stdin?.end(JSON.stringify({ tool_input: { command } }));
	});
}

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event) => {
		if (event.toolName !== "bash") return undefined;
		const command = event.input.command as string;
		if (!command?.trim()) return undefined;
		const reason = await ask(command);
		return reason ? { block: true, reason } : undefined;
	});
}
