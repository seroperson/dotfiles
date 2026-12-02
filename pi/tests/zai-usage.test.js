import { expect, spyOn, test } from "bun:test";
import zaiUsage from "../extensions/zai-usage.ts";

const response = {
	ok: true,
	json: async () => ({ data: { limits: [{ unit: 3, percentage: 12 }] } }),
};

for (const change of ["none", "model_select", "session_shutdown"]) {
	test(`quota refresh does not block Pi and handles ${change}`, async () => {
		const originalKey = process.env.ZAI_API_KEY;
		process.env.ZAI_API_KEY = "test-key";
		let finishFetch;
		const fetchQuota = spyOn(globalThis, "fetch").mockImplementation(() => new Promise((resolve) => {
			finishFetch = resolve;
		}));
		try {
			const handlers = new Map();
			const statuses = new Map();
			zaiUsage({ on: (event, handler) => handlers.set(event, handler) });
			const ctx = { hasUI: true, model: { provider: "zai" }, ui: {
				setStatus: (key, value) => value === undefined ? statuses.delete(key) : statuses.set(key, value),
			} };
			expect(handlers.get("session_start")({}, ctx)).toBeUndefined();
			expect(handlers.get("turn_end")({}, ctx)).toBeUndefined();
			expect(fetchQuota).toHaveBeenCalledTimes(1);
			if (change === "model_select") ctx.model = { provider: "another-provider" };
			if (change !== "none") handlers.get(change)({}, ctx);
			finishFetch(response);
			await new Promise((resolve) => setImmediate(resolve));
			expect(statuses.get("zai-usage:5h")).toBe(change === "none" ? "5h 12%" : undefined);
			expect(fetchQuota.mock.calls[0][1].signal.aborted).toBe(change === "session_shutdown");
		} finally {
			fetchQuota.mockRestore();
			if (originalKey === undefined) delete process.env.ZAI_API_KEY;
			else process.env.ZAI_API_KEY = originalKey;
		}
	});
}
