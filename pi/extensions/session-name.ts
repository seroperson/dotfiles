/**
 * Session display name in the pi-starship footer.
 *
 * pi-starship has no session module, so the /name label rides the same
 * extension_status channel as zai-usage's quota columns. Footer statuses share
 * one styled group and keep first-insertion order, and zai-usage must stay
 * last because its raw SGR text owns the powerline cap - alphabetical load
 * order inside ~/.pi/agent/extensions gives this file the first slot. The name
 * renders on the sapphire [context] background the group already carries, so
 * it publishes plain text: no icons, no colors of its own. Cleared when the
 * session has no name, which also covers /new and /resume landing elsewhere
 */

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
