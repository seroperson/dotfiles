import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const QUOTA_URL = "https://api.z.ai/api/monitor/usage/quota/limit";
const TTL_MS = 60_000;
const WINDOWS = [[3, "5h"], [6, "wk"]] as const;

type Limit = { unit: number; percentage?: number; usage?: number; remaining?: number };
type Quota = { error?: string; limits: Limit[] };

function percent(limit: Limit): number {
	if (typeof limit.percentage === "number") return Math.round(limit.percentage);
	const total = limit.usage ?? 0;
	return total ? Math.round((100 * (total - (limit.remaining ?? 0))) / total) : 0;
}

function publishQuota(ctx: ExtensionContext, quota?: Quota) {
	ctx.ui.setStatus("zai-usage", undefined);
	for (const [unit, label] of WINDOWS) {
		const limit = quota?.limits.find((entry) => entry.unit === unit);
		const text = unit === 3 && quota?.error
			? `Z.ai ${quota.error}`
			: limit ? `${label} ${percent(limit)}%` : undefined;
		ctx.ui.setStatus(`zai-usage:${label}`, text);
	}
}

async function fetchQuota(signal: AbortSignal): Promise<Quota | undefined> {
	const key = process.env.ZAI_API_KEY;
	if (!key) return undefined;

	const response = await fetch(QUOTA_URL, { headers: { Authorization: `Bearer ${key}` }, signal });
	if (!response.ok) return { error: `http${response.status}`, limits: [] };

	const body = (await response.json()) as { data?: { limits?: Limit[] } };
	return { limits: body.data?.limits ?? [] };
}

export default function (pi: ExtensionAPI) {
	let cache: { at: number; quota: Quota } | undefined;
	let pending: AbortController | undefined;
	const refresh = (ctx: ExtensionContext) => {
		if (!ctx.hasUI) return;
		if (ctx.model?.provider !== "zai") {
			publishQuota(ctx);
			return;
		}
		if (cache && Date.now() - cache.at < TTL_MS) {
			publishQuota(ctx, cache.quota);
			return;
		}
		if (pending) return;
		const request = pending = new AbortController();
		void fetchQuota(AbortSignal.any([request.signal, AbortSignal.timeout(5_000)]))
			.then((quota) => {
				if (request.signal.aborted) return;
				if (quota) cache = { at: Date.now(), quota };
				if (ctx.model?.provider === "zai") publishQuota(ctx, quota);
			})
			.catch(() => {})
			.finally(() => {
				if (pending === request) pending = undefined;
			});
	};

	pi.on("session_start", (_event, ctx) => refresh(ctx));
	pi.on("model_select", (_event, ctx) => refresh(ctx));
	pi.on("turn_end", (_event, ctx) => refresh(ctx));
	pi.on("session_shutdown", () => {
		pending?.abort();
		pending = undefined;
	});
}
