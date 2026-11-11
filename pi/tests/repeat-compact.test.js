import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { isAntiRepeatStop, isRepeatError } from "../extensions/repeat-compact.ts";

const SESSION = `${homedir()}/.pi/agent/sessions/-hunt-re/2026-11-09T00-39-02-180Z_01a1bdbe-8524-7349-a11d-839244ad57ca.jsonl`;

test("detects the recorded provider repeat errors and nothing else", () => {
	const messages = readFileSync(SESSION, "utf8")
		.split("\n")
		.filter(Boolean)
		.map((line) => JSON.parse(line))
		.filter((e) => e.type === "message")
		.map((e) => e.message);
	const hits = messages.filter(isRepeatError);
	expect(hits.length).toBe(3);
	expect(hits.every((m) => m.errorMessage === "Provider finish_reason: repeat")).toBe(true);
	expect(messages.filter((m) => !m.errorMessage?.includes("repeat")).some(isRepeatError)).toBe(false);
});

test("anti-repeat events", () => {
	expect(isAntiRepeatStop({ type: "corrected" })).toBe(true);
	expect(isAntiRepeatStop({ type: "stopped" })).toBe(true);
	expect(isAntiRepeatStop({ type: "detected" })).toBe(false);
});
