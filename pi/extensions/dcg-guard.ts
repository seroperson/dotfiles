import { execFile } from "node:child_process";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const TIMEOUT_MS = 5000;

type Verdict = { allow: boolean; reason: string };

// `dcg hook` rather than bare `dcg`: the latter rewrites claude/settings.json
// to a store path a later nix GC breaks. --batch because every other mode
// signals allow by printing nothing, which a crash also does
// Unlike comment-guard.ts this fails closed - no verdict means block
function ask(command: string): Promise<Verdict> {
	return new Promise((done) => {
		const child = execFile("dcg", ["hook", "--batch"], { timeout: TIMEOUT_MS }, (error, stdout) => {
			// deny exits non-zero, so stdout is parsed before error is consulted
			let decision: string | undefined;
			let rule: string | undefined;
			try {
				const out = JSON.parse(stdout) as { decision?: string; rule_id?: string };
				decision = out.decision;
				rule = out.rule_id;
			} catch {
				// fall through to the no-verdict branch below
			}
			if (decision === "allow") return done({ allow: true, reason: "" });
			if (decision === "deny") {
				return done({ allow: false, reason: `blocked by ${rule ?? "dcg"} - run 'dcg explain'` });
			}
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
