/**
 * Blocks edits that bury code under comments.
 *
 * Claude Code runs claude/hooks/comment-guard.ts as a PreToolUse command hook;
 * pi has no hook mechanism, so this feeds the same script over stdin and turns
 * its verdict into a tool_call block. The rules live in that one file, so the
 * two agents cannot drift. If it is missing or slow, the edit goes through.
 */

import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { executionCwd } from "./lib/execution-cwd.ts";

const GUARD = join(homedir(), ".claude", "hooks", "comment-guard.ts");
const TIMEOUT_MS = 5000;

function ask(toolInput: unknown, cwd: string): Promise<string | undefined> {
	return new Promise((done) => {
		const child = execFile("bun", [GUARD], { cwd, timeout: TIMEOUT_MS }, (error, stdout) => {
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
		child.stdin?.on("error", () => {});
		child.stdin?.end(JSON.stringify({ tool_input: toolInput, cwd }));
	});
}

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event, ctx) => {
		if (event.toolName !== "edit" && event.toolName !== "write") return undefined;
		try {
			const reason = await ask(event.input, executionCwd(pi, ctx));
			return reason ? { block: true, reason } : undefined;
		} catch (error) {
			return { block: true, reason: error instanceof Error ? error.message : String(error) };
		}
	});
}
