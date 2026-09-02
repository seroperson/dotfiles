/**
 * Z.ai plan usage in the pi footer, as powerline columns.
 *
 * Replaces @alexanderfortin/pi-zai-usage, which matches quota windows on
 * `type === "TOKENS_LIMIT"` and so renders <err:nolimit> on plans that report
 * CREDIT_LIMIT instead. Only `unit` actually identifies the window, so that is
 * all this matches on.
 *
 * The rolling window (5h) and the weekly one each get their own column after
 * [context]'s sapphire one: lavender for 5h, mauve for the week, then the
 * footer's end cap. pi statuses are plain strings and pi-starship renders
 * every status in a single style, so the boundary arrows, both blocks and the
 * cap are painted with raw SGR codes embedded in this text - which is why
 * pi-starship.toml's root format ends at $extension_status with no cap of its
 * own, and why this must stay the last extension publishing a footer status:
 * statuses share one styled group, and anything after the cap would float
 * loose. claude-mcp.ts ("mcp") and session-name.ts ("session") are the other
 * two publishers, both ahead of this one through alphabetical load order.
 * Colors come from pi-starship.toml's active palette, read through smol-toml
 * by absolute path because pi's compiled-Bun runtime never touches disk for
 * bare specifiers (see smol-toml-resolve.ts)
 */

import { createRequire } from "node:module";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const QUOTA_URL = "https://api.z.ai/api/monitor/usage/quota/limit";
const TTL_MS = 60_000;
// unit 3 = rolling 5h window, 6 = weekly; 5 is the monthly web-search quota
const WINDOWS: Record<number, string> = { 3: "5h", 6: "wk" };
// the weekly window is the one that gets the last column
const WEEK_UNIT = 6;
// powerline right arrow (U+E0B0), spelled out because the literal glyph does
// not survive every editor/transport
const ARROW = String.fromCodePoint(0xe0b0);

type Limit = { unit: number; percentage?: number; usage?: number; remaining?: number };
type Quota = { error?: string; limits: Limit[] };
// palette roles: context = the [context] block the columns follow, rolling =
// the 5h column, week = the weekly column
type FooterColors = { context: string; rolling: string; week: string; text: string };

let cache: { at: number; text: string } | undefined;

const piRequire = createRequire(import.meta.url);

function footerColors(): FooterColors | undefined {
	try {
		const root = join(homedir(), ".pi/agent");
		const pkg = JSON.parse(
			readFileSync(join(root, "npm/node_modules/smol-toml/package.json"), "utf8"),
		) as { main?: string; exports?: { require?: string } };
		const { parse } = piRequire(
			join(root, "npm/node_modules/smol-toml", pkg.exports?.require ?? pkg.main),
		) as { parse: (source: string) => unknown };
		const doc = parse(readFileSync(join(root, "pi-starship.toml"), "utf8")) as {
			palette?: string;
			palettes?: Record<string, Record<string, string>>;
		};
		const palette = doc.palettes?.[doc.palette ?? ""];
		const hex = (role: string) => /^#([0-9a-f]{6})$/i.exec(palette?.[role] ?? "")?.[1];
		const context = hex("sapphire");
		const rolling = hex("lavender");
		const week = hex("mauve");
		const text = hex("crust");
		return context && rolling && week && text ? { context, rolling, week, text } : undefined;
	} catch {
		return undefined;
	}
}

function percent(limit: Limit): number {
	if (typeof limit.percentage === "number") return Math.round(limit.percentage);
	const total = limit.usage ?? 0;
	return total ? Math.round((100 * (total - (limit.remaining ?? 0))) / total) : 0;
}

function sgr(params: string): string {
	return `\x1b[${params}m`;
}

// expects the six hex digits without the leading #
function rgb(hex: string): string {
	return `${parseInt(hex.slice(0, 2), 16)};${parseInt(hex.slice(2, 4), 16)};${parseInt(hex.slice(4, 6), 16)}`;
}

// closes the footer on the terminal's default background
const endCap = (from: string) => sgr(`38;2;${rgb(from)};49`) + ARROW;

function statusText(quota: Quota, colors: FooterColors | undefined): string {
	const windows = quota.limits.filter((limit) => WINDOWS[limit.unit]).sort((a, b) => a.unit - b.unit);
	const week = windows.find((limit) => limit.unit === WEEK_UNIT);
	const rolling = windows.find((limit) => limit.unit !== WEEK_UNIT);

	if (!colors) {
		const parts = windows.map((limit) => `${WINDOWS[limit.unit]} ${percent(limit)}%`);
		if (quota.error) parts.unshift(`Z.ai ${quota.error}`);
		return parts.join(" ");
	}

	// the footer stands on [context]'s color when this status begins
	let from = colors.context;
	let text = "";
	const column = (to: string, body: string) => {
		text += sgr(`38;2;${rgb(from)};48;2;${rgb(to)}`) + ARROW;
		text += sgr(`38;2;${rgb(colors.text)};48;2;${rgb(to)};1`) + ` ${body} `;
		from = to;
	};
	if (quota.error) column(colors.rolling, `Z.ai ${quota.error}`);
	else if (rolling) column(colors.rolling, `${WINDOWS[rolling.unit]} ${percent(rolling)}%`);
	if (week) column(colors.week, `${WINDOWS[WEEK_UNIT]} ${percent(week)}%`);
	return text + endCap(from);
}

async function fetchQuota(): Promise<Quota | undefined> {
	const key = process.env.ZAI_API_KEY;
	if (!key) return undefined;

	const response = await fetch(QUOTA_URL, { headers: { Authorization: `Bearer ${key}` } });
	if (!response.ok) return { error: `http${response.status}`, limits: [] };

	const body = (await response.json()) as { data?: { limits?: Limit[] } };
	return { limits: body.data?.limits ?? [] };
}

export default function (pi: ExtensionAPI) {
	const refresh = async (ctx: ExtensionContext) => {
		if (!ctx.hasUI) return;
		const colors = footerColors();
		// the quota is meaningless while a non-zai model drives the session, but
		// the end cap still has to render - this text owns the footer's closing
		// arrow in every state
		if (ctx.model?.provider !== "zai") {
			ctx.ui.setStatus("zai-usage", colors && endCap(colors.context));
			return;
		}
		if (cache && Date.now() - cache.at < TTL_MS) {
			ctx.ui.setStatus("zai-usage", cache.text);
			return;
		}
		try {
			const quota = await fetchQuota();
			if (!quota) {
				ctx.ui.setStatus("zai-usage", colors && endCap(colors.context));
				return;
			}
			const text = statusText(quota, colors);
			cache = { at: Date.now(), text };
			ctx.ui.setStatus("zai-usage", text);
		} catch {
			// keep the last good value rather than flashing an error on a blip
		}
	};

	pi.on("session_start", async (_event, ctx) => refresh(ctx));
	pi.on("model_select", async (_event, ctx) => refresh(ctx));
	pi.on("turn_end", async (_event, ctx) => refresh(ctx));
}
