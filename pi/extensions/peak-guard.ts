// the schedule lives in claude/hooks/peak-guard.sh, shared with the OpenCode hooks plugin and the herdr tab bar
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { peak } from "./lib/claude-hooks.ts";

type Model = { id?: string; provider?: string; baseUrl?: string };
type Context = {
	model?: Model;
	models?: { current?: () => Model | undefined };
	hasUI?: boolean;
	ui: { notify(message: string, level: string): void };
	abort(): void;
};

function stopReason(ctx: Context) {
	// omp documents models.current() as the live model across /model switches
	const model = ctx.models?.current?.() ?? ctx.model;
	return model?.provider ? peak(model.provider, model.baseUrl ?? "", model.id ?? "") : undefined;
}

function tell(ctx: Context, reason: string) {
	if (ctx.hasUI) ctx.ui.notify(reason, "warning");
}

export default function (pi: ExtensionAPI) {
	pi.on("input", async (_event, ctx) => {
		const reason = await stopReason(ctx as unknown as Context);
		if (!reason) return undefined;
		tell(ctx as unknown as Context, reason);
		// pi reads action, omp reads handled
		return { action: "handled", handled: true } as never;
	});

	pi.on("turn_start", async (_event, ctx) => {
		const reason = await stopReason(ctx as unknown as Context);
		if (!reason) return;
		tell(ctx as unknown as Context, reason);
		ctx.abort();
	});
}
