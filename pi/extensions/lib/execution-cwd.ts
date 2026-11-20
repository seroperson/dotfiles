import { homedir } from "node:os";
import { resolve } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

export function executionCwd(pi: ExtensionAPI, ctx: ExtensionContext, input: Record<string, unknown> = {}): string {
	const request: { sessionManager?: unknown; result?: { cwd: string; error?: string } } = {
		sessionManager: ctx?.sessionManager,
	};
	pi.events?.emit("pi-change-working-dir:resolve-execution-cwd", request);
	if (request.result?.error) throw new Error(request.result.error);
	const manager = ctx?.sessionManager as { getCwd?: () => string } | undefined;
	const base = request.result?.cwd ?? manager?.getCwd?.() ?? ctx?.cwd ?? process.cwd();
	const override = typeof input.cwd === "string" ? input.cwd : "";
	return override ? resolve(base, override.replace(/^~(?=\/|$)/, homedir())) : base;
}
