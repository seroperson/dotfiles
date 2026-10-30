import { expect, test } from "bun:test";
import guard from "../extensions/dcg-guard.ts";

function handler() {
	let callback;
	guard({
		on(event, fn) {
			expect(event).toBe("tool_call");
			callback = fn;
		},
	});
	return callback;
}

test("blocks RTK-wrapped destructive commands through the shared guard", async () => {
	const result = await handler()({
		toolName: "bash",
		input: { command: "rtk git reset --hard" },
	});
	expect(result.block).toBe(true);
	expect(result.reason).toContain("core.git:reset-hard");
});

test("allows safe commands and ignores other tools", async () => {
	const call = handler();
	expect(await call({ toolName: "bash", input: { command: "rtk git status --short" } })).toBeUndefined();
	expect(await call({ toolName: "read", input: { path: "a.ts" } })).toBeUndefined();
});
