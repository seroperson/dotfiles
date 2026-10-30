import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const TIMEOUT_MS = 10000;
const GUARD = join(homedir(), ".claude", "hooks", "dcg-guard.sh");

type Verdict = { allow: boolean; reason: string };

function ask(command: string): Promise<Verdict> {
	return new Promise((done) => {
		const child = execFile(GUARD, { timeout: TIMEOUT_MS }, (error, stdout) => {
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
		child.stdin?.end(JSON.stringify({ tool_name: "Bash", tool_input: { command } }));
	});
}

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event) => {
		if (event.toolName !== "bash") return undefined;
		const command = event.input.command as string;
		if (!command?.trim()) return undefined;
		const verdict = await ask(command);
		return verdict.allow ? undefined : { block: true, reason: verdict.reason };
	});
}
