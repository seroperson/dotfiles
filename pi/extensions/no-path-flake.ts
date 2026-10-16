// pi has no hook mechanism, so this feeds claude/hooks/no-path-flake.sh the tool input; if it is missing or slow, the call goes through

import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const GUARD = join(homedir(), ".claude", "hooks", "no-path-flake.sh");
const TIMEOUT_MS = 5000;
const TOOLS = new Set(["bash", "write", "edit"]);

function ask(toolInput: unknown): Promise<string | undefined> {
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
		child.stdin?.end(JSON.stringify({ tool_input: toolInput }));
	});
}

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event) => {
		if (!TOOLS.has(event.toolName)) return undefined;
		const reason = await ask(event.input);
		return reason ? { block: true, reason } : undefined;
	});
}
