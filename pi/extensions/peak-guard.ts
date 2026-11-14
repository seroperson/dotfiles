// the schedule lives in claude/hooks/peak-guard.sh, shared with the OpenCode hooks plugin and the herdr tab bar
import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const GUARD = join(homedir(), ".claude", "hooks", "peak-guard.sh");
const TIMEOUT_MS = 5000;

type Model = { provider?: string; baseUrl?: string };
type Context = {
	model?: Model;
	models?: { current?: () => Model | undefined };
	hasUI?: boolean;
	ui: { notify(message: string, level: string): void };
	abort(): void;
};

function peak(ctx: Context): Promise<string | undefined> {
	// omp documents models.current() as the live model across /model switches
	const model = ctx.models?.current?.() ?? ctx.model;
	if (!model?.provider) return Promise.resolve(undefined);
	return new Promise((done) => {
		execFile(GUARD, [model.provider!, model.baseUrl ?? ""], { timeout: TIMEOUT_MS }, (error, stdout) =>
			done(error ? undefined : String(stdout).trim() || undefined),
		);
	});
}

function tell(ctx: Context, reason: string) {
	if (ctx.hasUI) ctx.ui.notify(reason, "warning");
}

export default function (pi: ExtensionAPI) {
	pi.on("input", async (_event, ctx) => {
		const reason = await peak(ctx as unknown as Context);
		if (!reason) return undefined;
		tell(ctx as unknown as Context, reason);
		// pi reads action, omp reads handled
		return { action: "handled", handled: true } as never;
	});

	pi.on("turn_start", async (_event, ctx) => {
		const reason = await peak(ctx as unknown as Context);
		if (!reason) return;
		tell(ctx as unknown as Context, reason);
		ctx.abort();
	});
}
