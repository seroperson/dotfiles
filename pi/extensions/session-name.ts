import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const KEY = "session";
const MAX_LABEL = 30;

function label(name: string): string {
	// control bytes survive /name via scripting and would corrupt the raw
	// status text; \s folds newlines and runs of padding into one space
	const text = name.replace(/[\u0000-\u001f\u007f\s]+/g, " ").trim();
	return text.length > MAX_LABEL ? `${text.slice(0, MAX_LABEL - 1)}…` : text;
}

export default function (pi: ExtensionAPI) {
	const publish = (ctx: ExtensionContext, name: string | undefined) => {
		if (!ctx.hasUI) return;
		const text = name ? label(name) : "";
		ctx.ui.setStatus(KEY, text || undefined);
	};

	pi.on("session_start", (_event, ctx) => publish(ctx, pi.getSessionName()));
	pi.on("session_info_changed", (event, ctx) => publish(ctx, event.name));
}
