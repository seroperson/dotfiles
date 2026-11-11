import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const MAX_COMPACTIONS = 3;
const WINDOW_MS = 2 * 60 * 60 * 1000;
const PROVIDER_REPEAT = /finish_reason:\s*repeat/i;

const INSTRUCTIONS =
	"The agent was stopped for repeating itself. Keep the task, every verified fact, the files and commits made, " +
	"and the approach that looped, named explicitly as the one not to retry.";
const FOLLOW_UP =
	"The session was compacted after a repeat loop. Continue the task from the summary with a different approach than the one that looped.";

export function isRepeatError(message: unknown): boolean {
	if (typeof message !== "object" || message === null) return false;
	const m = message as { role?: unknown; errorMessage?: unknown };
	return m.role === "assistant" && typeof m.errorMessage === "string" && PROVIDER_REPEAT.test(m.errorMessage);
}

export function isAntiRepeatStop(event: unknown): boolean {
	const type = (event as { type?: unknown } | null)?.type;
	return type === "corrected" || type === "stopped";
}

export default function (pi: ExtensionAPI) {
	let pending = false;
	let compacting = false;
	let started: number[] = [];

	pi.on("session_start", () => {
		pending = false;
		compacting = false;
		started = [];
	});

	pi.on("message_end", (event) => {
		if (isRepeatError(event.message)) pending = true;
	});

	pi.events.on("anti-repeat", (event) => {
		if (isAntiRepeatStop(event)) pending = true;
	});

	// agent_settled is the point where no extension will continue the run any more
	pi.on("agent_settled", (_event, ctx) => {
		if (!pending || compacting) return;
		pending = false;
		const now = Date.now();
		started = started.filter((t) => now - t < WINDOW_MS);
		if (started.length >= MAX_COMPACTIONS) {
			if (ctx.hasUI) ctx.ui.notify(`repeat-compact: cap of ${MAX_COMPACTIONS} compactions in 2 hours reached, not compacting`, "warning");
			return;
		}
		started.push(now);
		compacting = true;
		if (ctx.hasUI) ctx.ui.notify("repeat-compact: repeat loop detected, compacting the session", "info");
		ctx.compact({
			customInstructions: INSTRUCTIONS,
			onComplete: () => {
				compacting = false;
				pi.sendUserMessage(FOLLOW_UP);
			},
			onError: (error) => {
				compacting = false;
				if (ctx.hasUI) ctx.ui.notify(`repeat-compact: compaction failed: ${error.message}`, "error");
			},
		});
	});
}
