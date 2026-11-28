#!/usr/bin/env bun
/**
 * Rejects edits that bury code under comments.
 *
 * One implementation for every agent: Claude Code and codex run it as a
 * PreToolUse command hook, pi, omp and OpenCode reach it through the bridge in
 * pi/extensions/lib/claude-hooks.ts. It reads shape, never meaning, so
 * thresholds are calibrated against this repo's own hand-written files.
 * COMMENT_GUARD_OFF=1 lifts it.
 */

import { readFileSync } from "node:fs";
import { resolve } from "node:path";

type Args = Record<string, unknown>;

const SKIP = /\.(md|mdx|json|jsonc|ya?ml|toml|txt|lock|svg|html|csv|ini|env|patch|diff)$/i;
const BLOCK_OPEN = /^(\/\*|"""|''')/;
// a fragment can start inside a /* */ block, whose body lines carry only a leading star
const STAR = /^\*(\s|\/|$)/;
// the prose rules also read yaml and toml, whose # comments the density rules skip
const PROSE_SKIP = /\.(md|mdx|json|jsonc|txt|lock|svg|html|csv|ini|env|patch|diff)$/i;
const BANNER = /^\s*(\/\/|#|--|;;|\/\*|\*)\s*[-=*_#~]{6,}/;

// gloss is the load-bearing signal: this repo's densest real file sits at 0.35,
// narration bloat at 0.6-0.8. Block and density are loose backstops, set above
// what hand-written files here actually reach (11 lines, 0.47)
const MAX_GLOSS = 0.5;
const MAX_DENSITY = 0.6;
const MAX_BLOCK = 12;
const FLOOR = 8;

const str = (v: unknown) => (typeof v === "string" ? v : "");

// Claude Code and pi name these differently, so both spellings are probed
const toolPath = (ti: Args) => str(ti.file_path) || str(ti.notebook_path) || str(ti.path);

function addedLines(ti: Args): { lines: string[]; wholeFile: boolean } {
	const path = toolPath(ti);
	if (!path || SKIP.test(path)) return { lines: [], wholeFile: false };

	const whole = str(ti.content) || str(ti.new_source);
	if (whole) {
		const source = str(ti.source_path);
		if (!source) return { lines: whole.split("\n"), wholeFile: true };
		const before = new Set((readDisk(resolve(source)) ?? "").split("\n").map((l) => l.trim()));
		return { lines: whole.split("\n").filter((l) => !before.has(l.trim())), wholeFile: false };
	}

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

// markers come from the file's language, so a shell or nix `--flag` line is code, and spans matter: a docstring body has no marker
function classify(lines: string[], syn: Syntax): boolean[] {
	const cBlocks = syn.open.test("/*");
	const flags: boolean[] = [];
	let closer: string | undefined;
	let assigned = false;
	for (const line of lines) {
		const text = line.trim();
		if (closer) {
			flags.push(!assigned);
			if (text.includes(closer)) closer = undefined;
			continue;
		}
		const open = syn.open.exec(text);
		if (!open) {
			const comment = syn.line.test(text) || (cBlocks && STAR.test(text));
			flags.push(comment);
			const triple = syn.py && !comment ? openTriple(text) : undefined;
			if (triple) {
				closer = triple;
				assigned = true;
			}
			continue;
		}
		assigned = false;
		flags.push(true);
		const end = CLOSERS[open[1]] ?? open[1];
		if (!text.slice(open.index + open[0].length).includes(end)) closer = end;
	}
	return flags;
}

const quote = (line: string) => JSON.stringify(line.trim().slice(0, 70));

function verdict(lines: string[], wholeFile: boolean, syn: Syntax): string | undefined {
	const code = lines.filter((l) => l.trim());
	if (code.length === 0) return undefined;
	const flags = classify(code, syn);

	const banner = code.find((l, i) => flags[i] && BANNER.test(l));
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

type Syntax = { line: RegExp; open: RegExp; eol: RegExp; py?: boolean };
type Kind = "code" | "str" | "line" | "block" | "inline";
type Verdict = { density?: string; prose: string[] };

const NO_OPEN = /^(?!)/;
const NO_EOL = /^(?!)/;
const SLASH_EOL = /\s\/\/(?:\s|$)/;
const HASH_EOL = /\s#(?:\s|$)/;
const DASH_EOL = /\s--(?:\s|$)/;
const C_BLOCK = /^(\/\*)/;
const JSX_BLOCK = /^(\{\/\*|\/\*)/;
const HTML_BLOCK = /^(<!--|\/\*)/;
const PY_BLOCK = /^(?:[rRbBfFuU]{1,2})?("""|''')/;
const HASH = /^#(?!!)/;
const CLOSERS: Record<string, string> = { "/*": "*/", "{/*": "*/}", "<!--": "-->" };
const SYNTAX: [RegExp, Syntax][] = [
	[/\.(tsx?|mts|cts|jsx?|mjs|cjs)$/i, { line: /^\/\//, open: JSX_BLOCK, eol: SLASH_EOL }],
	[/\.(svelte|vue)$/i, { line: /^\/\//, open: HTML_BLOCK, eol: SLASH_EOL }],
	[
		/\.(cs|java|kts?|go|rs|[ch]|cc|cpp|hpp|swift|scala|proto|dart)$/i,
		{ line: /^\/\//, open: C_BLOCK, eol: SLASH_EOL },
	],
	[/\.php$/i, { line: /^(\/\/|#(?![[!]))/, open: C_BLOCK, eol: /\s(?:\/\/|#(?!\[))(?:\s|$)/ }],
	[/\.(tf|hcl)$/i, { line: /^(#(?!!)|\/\/)/, open: C_BLOCK, eol: /\s(?:#|\/\/)(?:\s|$)/ }],
	[/\.nix$/i, { line: HASH, open: C_BLOCK, eol: HASH_EOL }],
	[/\.(pyi?|ipynb)$/i, { line: HASH, open: PY_BLOCK, eol: HASH_EOL, py: true }],
	[/\.(sql|hs|elm)$/i, { line: /^--/, open: C_BLOCK, eol: DASH_EOL }],
	[/\.lua$/i, { line: /^--/, open: NO_OPEN, eol: DASH_EOL }],
	[/\.(el|lisp|clj|cljs|scm)$/i, { line: /^;;/, open: NO_OPEN, eol: NO_EOL }],
	[/\.css$/i, { line: /^(?!)/, open: C_BLOCK, eol: NO_EOL }],
	[/\.(scss|sass|less)$/i, { line: /^\/\//, open: C_BLOCK, eol: SLASH_EOL }],
	[
		/(\.(sh|bash|zsh|fish|ya?ml|toml|rb|pl|pm|r|exs?|mk)|\.(z|ba)?shrc|(^|\/)(Justfile|Dockerfile|Containerfile|Makefile|\.envrc))$/i,
		{ line: HASH, open: NO_OPEN, eol: HASH_EOL },
	],
];
const GENERIC: Syntax = { line: /^(\/\/|#(?!!)|--(?=\s|-|$)|;;)/, open: BLOCK_OPEN, eol: NO_EOL };
const SHEBANG: [RegExp, string][] = [
	[/\b(ba|z|da|k)?sh\b|\b(ruby|perl)\b/, "x.sh"],
	[/\bpython/, "x.py"],
	[/\b(node|bun|deno|tsx)\b/, "x.ts"],
];

function syntaxFor(path: string, text: () => string): Syntax {
	const hit = SYNTAX.find(([re]) => re.test(path));
	if (hit) return hit[1];
	const bang = /^#!(.*)/.exec(text())?.[1] ?? "";
	const probe = SHEBANG.find(([re]) => re.test(bang))?.[1];
	return (probe && SYNTAX.find(([re]) => re.test(probe))?.[1]) || GENERIC;
}

// a triple quote right after an expression token opens a string unless the same line closes it
const TRIPLE_OPENER = /(?:^|[=([{,:]|\breturn|\byield)\s*[rRbBfFuU]{0,2}("""|''')/;
const openTriple = (text: string): string | undefined => {
	const m = TRIPLE_OPENER.exec(text.replace(/\s#.*$/, ""));
	return m && !text.slice(m.index + m[0].length).includes(m[1]) ? m[1] : undefined;
};

function kinds(lines: string[], syn: Syntax): Kind[] {
	const out: Kind[] = [];
	let closer: string | undefined;
	let inside: Kind = "block";
	for (const line of lines) {
		const text = line.trim();
		if (closer) {
			out.push(inside);
			const closes = inside === "str" ? text.split(closer).length % 2 === 0 : text.includes(closer);
			if (closes) closer = undefined;
			continue;
		}
		const open = syn.open.exec(text)?.[1];
		if (open) {
			const end = CLOSERS[open] ?? open;
			if (!text.slice(open.length).includes(end)) {
				closer = end;
				inside = "block";
				out.push("block");
			} else {
				out.push(text.endsWith(end) ? "inline" : "block");
			}
			continue;
		}
		if (syn.line.test(text)) {
			out.push("line");
			continue;
		}
		const triple = syn.py ? openTriple(text) : undefined;
		if (triple) {
			closer = triple;
			inside = "str";
		}
		out.push(triple ? "str" : "code");
	}
	return out;
}

function readDisk(path: string): string | undefined {
	try {
		return readFileSync(path, "utf8").replace(/\r\n/g, "\n");
	} catch {
		return undefined;
	}
}

function cellSource(disk: string | undefined, ti: Args): string {
	if (!disk || ti.edit_mode === "insert") return "";
	try {
		const cells = (JSON.parse(disk) as { cells?: { id?: unknown; source?: unknown }[] }).cells ?? [];
		const source = cells.find((c) => c.id === ti.cell_id)?.source;
		return Array.isArray(source) ? source.join("") : str(source);
	} catch {
		return "";
	}
}

type Rebuilt = { post: string; pre: string; edges: Set<number> };

// the hook fires before the edit lands, so the post-edit text is rebuilt from the on-disk file
function postEdit(ti: Args, path: string): Rebuilt | undefined {
	const disk = readDisk(resolve(str(ti.source_path) || path));
	const whole = str(ti.content) || str(ti.new_source);
	if (whole) return { post: whole, pre: ti.content ? (disk ?? "") : cellSource(disk, ti), edges: new Set() };

	const edits = (Array.isArray(ti.edits) ? ti.edits : [ti]) as Args[];
	const pairs = edits
		.map((e) => ({
			old: str(e.oldText) || str(e.old_string),
			neu: str(e.newText) || str(e.new_string),
			all: e.replace_all === true,
		}))
		.filter((p) => p.old || p.neu);
	if (!pairs.some((p) => p.neu)) return undefined;

	if (disk !== undefined) {
		let post = disk;
		let ok = true;
		for (const p of pairs) {
			if (!p.old || !post.includes(p.old)) {
				ok = false;
				break;
			}
			post = p.all ? post.split(p.old).join(p.neu) : post.replace(p.old, () => p.neu);
		}
		if (ok) return { post, pre: disk, edges: new Set() };
	}

	// the neighbours of a bare fragment are unknown, so its first and last lines are never judged alone
	const added = pairs.filter((p) => p.neu);
	const edges = new Set<number>();
	let at = 0;
	for (const p of added) {
		const count = p.neu.split("\n").length;
		edges.add(at).add(at + count - 1);
		at += count + 1;
	}
	return { post: added.map((p) => p.neu).join("\n\n"), pre: pairs.map((p) => p.old).join("\n\n"), edges };
}

// a quoted span may carry a literal dash, and an apostrophe inside a word opens none
const QUOTED = /"[^"\n]*"|`[^`\n]*`|(?<!\w)'[^'\n]*'(?!\w)/g;
const LONG_DASH = /[—―]|\s–\s/;
const NARRATION = [
	/(?<!\b(?:is|are|be|been|being)\s)\bused to (live|ship|keep)\b/i,
	/\bpreviously lived\b/i,
	/\b(it|this|that|\w+\(\))\s+previously returned\b/i,
	/\b(uses|returns|calls|reads)\b.*\binstead of the (old|former)\b/i,
	/\bnow (uses|returns|calls|reads)\b.*\binstead of\b/i,
];

function commentText(text: string, kind: Kind, syn: Syntax): string {
	if (kind === "line") return text.replace(syn.line, "").trim();
	return text
		.replace(/^(?:[rRbBfFuU]{1,2})?(\{\/\*+|\/\*+|<!--|"""|'''|\*(?!\/))/, "")
		.replace(/(\*+\/\}?|-->|"""|''')$/, "")
		.trim();
}

function eolComment(text: string, syn: Syntax): string | undefined {
	const masked = text.replace(QUOTED, (m) => "_".repeat(m.length));
	const hit = syn.eol.exec(masked);
	return hit ? text.slice(hit.index + hit[0].length).trim() : undefined;
}

const isCode = (k: Kind | undefined) => k === undefined || k === "code" || k === "str";

function proseHits(ti: Args): string[] {
	const path = str(ti.file_path) || str(ti.notebook_path) || str(ti.path);
	if (!path || PROSE_SKIP.test(path)) return [];
	const rec = postEdit(ti, path);
	if (!rec) return [];

	const syn = syntaxFor(path, () => rec.post);
	const lines = rec.post.split("\n");
	const kind = kinds(lines, syn);
	const preLines = rec.pre.split("\n").map((l) => l.trim());
	const before = new Set(preLines);
	const beforeEol = new Set(preLines.map((l) => eolComment(l, syn)));
	const hits: string[] = [];
	for (let i = 0; i < lines.length; i++) {
		const raw = lines[i].trim();
		if (kind[i] === "str" || !raw || before.has(raw)) continue;
		let text: string;
		let oneLine: boolean;
		if (kind[i] === "code") {
			const eol = eolComment(raw, syn);
			if (eol === undefined || beforeEol.has(eol)) continue;
			text = eol;
			oneLine = true;
		} else {
			text = commentText(raw, kind[i], syn);
			const alone = !rec.edges.has(i) && isCode(kind[i - 1]) && isCode(kind[i + 1]);
			oneLine = kind[i] === "inline" || (kind[i] === "line" && alone);
		}
		const hit = (rule: string, fix: string) => hits.push(`${quote(raw)} (${rule}): ${fix}`);

		const bare = text.replace(QUOTED, "");
		if (LONG_DASH.test(bare)) hit("long-dash", 'use " - " instead of the dash');
		if (oneLine && text.endsWith(".") && !text.endsWith("..")) hit("trailing-period", 'drop the trailing "."');
		if (!text.includes("@deprecated") && NARRATION.some((re) => re.test(bare))) {
			hit("narration", "state the why instead of the history");
		}
	}
	return hits;
}

export function check(toolInput: Args): Verdict | undefined {
	if (process.env.COMMENT_GUARD_OFF === "1") return undefined;
	const added = addedLines(toolInput);
	const path = toolPath(toolInput);
	const density =
		added.lines.length > 0
			? verdict(
					added.lines,
					added.wholeFile,
					syntaxFor(path, () => str(toolInput.content) || readDisk(resolve(path)) || ""),
				)
			: undefined;
	const prose = proseHits(toolInput);
	return density || prose.length > 0 ? { density, prose } : undefined;
}

export function denialReason({ density, prose }: Verdict): string {
	const parts: string[] = [];
	if (density) {
		parts.push(
			`Comment guard: this edit was rejected because ${density}. Per the # Comments rules, a comment ` +
				"earns its place only by stating a non-obvious why - an invariant, a workaround, a constraint not " +
				"visible from the code - and it gets one line. Delete the ones that restate the code, condense the " +
				"rest to a single line each, and resend. Nothing else about the edit needs to change.",
		);
	}
	if (prose.length > 0) {
		const shown = prose.slice(0, 8).map((h) => `- ${h}`);
		if (prose.length > 8) shown.push(`- and ${prose.length - 8} more`);
		const lead = density ? "Also, the" : "Comment guard: this edit was rejected because the";
		parts.push(
			`${lead} comments it adds break the # Comments style rules:\n${shown.join("\n")}\n` +
				`Apply each fix and resend.${density ? "" : " Nothing else about the edit needs to change."}`,
		);
	}
	return parts.join("\n\n");
}

if (import.meta.main && process.argv[2] === "--batch") {
	const inputs: Args[] = JSON.parse(await Bun.stdin.text());
	for (const input of inputs) {
		const reason = check(input);
		if (reason) {
			printDenial(reason);
			break;
		}
	}
} else if (import.meta.main) {
	let reason: Verdict | undefined;
	try {
		const payload = JSON.parse(await Bun.stdin.text()) as Args;
		reason = check((payload.tool_input ?? payload) as Args);
	} catch {
		// a guard that cannot parse its input must not brick editing
		reason = undefined;
	}
	if (reason) {
		printDenial(reason);
	}
}

function printDenial(reason: Verdict) {
	console.log(JSON.stringify({
		hookSpecificOutput: {
			hookEventName: "PreToolUse",
			permissionDecision: "deny",
			permissionDecisionReason: denialReason(reason),
		},
	}));
}
