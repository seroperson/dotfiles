#!/usr/bin/env bun
/**
 * Rejects edits that bury code under comments.
 *
 * One implementation for both agents: Claude Code runs it as a PreToolUse
 * command hook, pi shells out to it from pi/extensions/comment-guard.ts. It
 * reads shape, never meaning, so thresholds are calibrated against this repo's
 * own hand-written files. COMMENT_GUARD_OFF=1 lifts it.
 */

type Args = Record<string, unknown>;

const SKIP = /\.(md|mdx|json|jsonc|ya?ml|toml|txt|lock|svg|html|csv|ini|env|patch|diff)$/i;
const LINE = /^(\/\/|#(?!!)|--|;;|\*(?!\/))/;
const BLOCK_OPEN = /^(\/\*|"""|''')/;
const BANNER = /^\s*(\/\/|#|--|\/\*|\*)\s*[-=*_#~]{6,}/;

// gloss is the load-bearing signal: this repo's densest real file sits at 0.35,
// narration bloat at 0.6-0.8. Block and density are loose backstops, set above
// what hand-written files here actually reach (11 lines, 0.47)
const MAX_GLOSS = 0.5;
const MAX_DENSITY = 0.6;
const MAX_BLOCK = 12;
const FLOOR = 8;

const str = (v: unknown) => (typeof v === "string" ? v : "");

// Claude Code and pi name these differently, so both spellings are probed
function addedLines(ti: Args): { lines: string[]; wholeFile: boolean } {
	const path = str(ti.file_path) || str(ti.notebook_path) || str(ti.path);
	if (!path || SKIP.test(path)) return { lines: [], wholeFile: false };

	const whole = str(ti.content) || str(ti.new_source);
	if (whole) return { lines: whole.split("\n"), wholeFile: true };

	const edits = Array.isArray(ti.edits) ? (ti.edits as Args[]) : [ti];
	const out: string[] = [];
	for (const edit of edits) {
		const newText = str(edit.newText) || str(edit.new_string);
		if (!newText) continue;
		// trimmed, so reindentation does not read as an addition
		const before = new Set(
			(str(edit.oldText) || str(edit.old_string)).split("\n").map((l) => l.trim()),
		);
		out.push(...newText.split("\n").filter((l) => !before.has(l.trim())));
	}
	return { lines: out, wholeFile: false };
}

// spans matter: a docstring body carries no comment marker of its own
function classify(lines: string[]): boolean[] {
	const flags: boolean[] = [];
	let closer: string | undefined;
	for (const line of lines) {
		const text = line.trim();
		if (closer) {
			flags.push(true);
			if (text.includes(closer)) closer = undefined;
			continue;
		}
		const open = BLOCK_OPEN.exec(text)?.[1];
		if (!open) {
			flags.push(LINE.test(text));
			continue;
		}
		flags.push(true);
		const end = open === "/*" ? "*/" : open;
		if (!text.slice(open.length).includes(end)) closer = end;
	}
	return flags;
}

const quote = (line: string) => JSON.stringify(line.trim().slice(0, 70));

function verdict(lines: string[], wholeFile: boolean): string | undefined {
	const code = lines.filter((l) => l.trim());
	if (code.length === 0) return undefined;
	const flags = classify(code);

	const banner = code.find((l) => BANNER.test(l));
	if (banner) return `it adds a section-banner comment, ${quote(banner)}`;

	// a module header is house style, so the per-body rules start below one
	let from = 0;
	if (wholeFile) {
		let i = code[0].startsWith("#!") ? 1 : 0;
		if (flags[i]) {
			while (i < code.length && flags[i]) i++;
			from = i;
		}
	}
	const body = code.slice(from);
	const bodyFlags = flags.slice(from);

	let run = 0;
	let runStart = "";
	let longest = 0;
	let start = "";
	for (let i = 0; i < body.length; i++) {
		if (!bodyFlags[i]) {
			run = 0;
			continue;
		}
		if (run === 0) runStart = body[i];
		run++;
		if (run > longest) {
			longest = run;
			start = runStart;
		}
	}
	if (longest > MAX_BLOCK) {
		return `it adds a ${longest}-line comment block starting at ${quote(start)}`;
	}

	const bodyComments = bodyFlags.filter(Boolean).length;
	const statements = body.length - bodyComments;
	let glosses = 0;
	for (let i = 0; i < body.length - 1; i++) {
		if (bodyFlags[i] && !bodyFlags[i + 1]) glosses++;
	}
	if (body.length >= FLOOR && statements > 0 && glosses / statements > MAX_GLOSS) {
		return `${glosses} of its ${statements} added statements carry a comment restating them`;
	}

	const comments = flags.filter(Boolean).length;
	if (code.length >= FLOOR && comments / code.length > MAX_DENSITY) {
		return `${comments} of its ${code.length} added lines are comments`;
	}
	return undefined;
}

export function check(toolInput: Args): string | undefined {
	if (process.env.COMMENT_GUARD_OFF === "1") return undefined;
	const added = addedLines(toolInput);
	return verdict(added.lines, added.wholeFile);
}

export function denialReason(reason: string): string {
	return (
		`Comment guard: this edit was rejected because ${reason}. Per the # Comments rules, a comment ` +
		"earns its place only by stating a non-obvious why - an invariant, a workaround, a constraint not " +
		"visible from the code - and it gets one line. Delete the ones that restate the code, condense the " +
		"rest to a single line each, and resend. Nothing else about the edit needs to change."
	);
}

if (import.meta.main) {
	let reason: string | undefined;
	try {
		const payload = JSON.parse(await Bun.stdin.text()) as Args;
		reason = check((payload.tool_input ?? payload) as Args);
	} catch {
		// a guard that cannot parse its input must not brick editing
		reason = undefined;
	}
	if (reason) {
		console.log(
			JSON.stringify({
				hookSpecificOutput: {
					hookEventName: "PreToolUse",
					permissionDecision: "deny",
					permissionDecisionReason: denialReason(reason),
				},
			}),
		);
	}
}
