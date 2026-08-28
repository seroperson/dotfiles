/**
 * Claude Code-style thinking keywords.
 *
 * A keyword anywhere in a message is stripped out and bumps the thinking
 * level for that single turn, restoring the previous level once the agent
 * settles: "think hard"/"thinkhard" -> high, "think harder"/"thinkharder" ->
 * xhigh, "ultrathink" -> max. Bare "think" is deliberately not a keyword - it
 * shows up in ordinary prose ("I think this is fine") and would both strip the
 * word and hijack the level. A message that is only the keyword pins the
 * level instead, like a quick /settings toggle.
 *
 * Highlight-only keywords are never hardcoded, they are retrieved from their
 * owners at render time (re-read when the source file's mtime changes):
 * - the workflows-mode trigger word comes from pi-dynamic-workflows' own
 *   settings, so the highlight always matches what actually arms the mode;
 *   /workflows-trigger word changes apply live
 * - any words in ~/.pi/agent/highlights.json (JSON array of strings) are
 *   highlighted too
 * For the animated rainbow variant see pi's examples/extensions/rainbow-editor.ts.
 */

import { readFileSync, statSync } from "node:fs";
import { createHash } from "node:crypto";
import { homedir } from "node:os";
import { basename, join, resolve } from "node:path";
import {
	CustomEditor,
	type ExtensionAPI,
	type KeybindingsManager,
} from "@earendil-works/pi-coding-agent";
import type { EditorTheme, TUI } from "@earendil-works/pi-tui";

// strongest first, so the first match wins
const KEYWORD_LEVELS: Array<[RegExp, string]> = [
	[/\bultrathink\b/i, "max"],
	[/\bthink ?hard(?:er)\b/i, "xhigh"],
	[/\bthink ?hard\b/i, "high"],
];

const STRIP = /\s*\b(?:ultrathink|think ?hard(?:er)?)\b\s*/gi;
const THINKING_HIGHLIGHT = "\\b(?:ultrathink|think ?hard(?:er)?)\\b";

const WORKFLOWS_DIR = join(homedir(), ".pi/workflows");
const HIGHLIGHTS_FILE = join(homedir(), ".pi/agent/highlights.json");

function escapeRegExp(text: string): string {
	return text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function readJson(path: string): unknown {
	try {
		return JSON.parse(readFileSync(path, "utf-8"));
	} catch {
		return undefined;
	}
}

function mtime(path: string): number | undefined {
	try {
		return statSync(path).mtimeMs;
	} catch {
		return undefined;
	}
}

// mirrors pi-dynamic-workflows' normalizeKeywordTriggerWord
function normalizeTriggerWord(value: unknown): string | undefined {
	if (typeof value !== "string") return undefined;
	const word = value.trim();
	if (!word || word.startsWith("/") || /\s/.test(word)) return undefined;
	return word;
}

// pi-dynamic-workflows scopes project settings by cwd under ~/.pi/workflows/projects/
function projectSettingsPath(cwd: string): string {
	const abs = resolve(cwd);
	const slug = basename(abs) || "project";
	const hash = createHash("sha256").update(abs).digest("hex").slice(0, 12);
	return join(WORKFLOWS_DIR, "projects", `${slug}-${hash}`, "settings.json");
}

function workflowTriggerWord(cwd: string): string | undefined {
	const globalSettings = readJson(join(WORKFLOWS_DIR, "settings.json"));
	const projectSettings = readJson(projectSettingsPath(cwd));
	const merged = { ...(globalSettings as object), ...(projectSettings as object) };
	if ((merged as { keywordTriggerEnabled?: unknown }).keywordTriggerEnabled === false) return undefined;
	return normalizeTriggerWord((merged as { keywordTriggerWord?: unknown }).keywordTriggerWord) ?? "workflow";
}

// same boundaries as pi-dynamic-workflows' triggerRegex: slash commands, paths
// and identifier-like text stay untouched; the default word gets its plural
function triggerPattern(word: string): string {
	const plural = word.toLowerCase() === "workflow" ? "s?" : "";
	return `(?<![/\\p{ID_Continue}$-])(?<!\\\\)${escapeRegExp(word)}${plural}(?![/\\p{ID_Continue}$-])(?!\\\\)`;
}

function userHighlightPattern(): string {
	const parsed = readJson(HIGHLIGHTS_FILE);
	const words = Array.isArray(parsed)
		? parsed.filter((w): w is string => typeof w === "string" && w.trim().length > 0)
		: [];
	// same path-safe boundaries as trigger words, so plain \b pitfalls are
	// avoided (words ending in non-word chars would never match otherwise)
	return [...new Set(words.map((w) => w.trim()))]
		.map((w) => `(?<![//\p{ID_Continue}$-])${escapeRegExp(w)}(?![//\p{ID_Continue}$-])`)
		.join("|");
}

// composite highlight regex, rebuilt when a source file changes on disk
let highlightCache: { key: string; re: RegExp } | undefined;

function highlightRegex(cwd: string): RegExp | undefined {
	const files = [join(WORKFLOWS_DIR, "settings.json"), projectSettingsPath(cwd), HIGHLIGHTS_FILE];
	const key = files.map(mtime).join(",");
	if (highlightCache?.key === key) return highlightCache.re;

	const sources = [THINKING_HIGHLIGHT];
	const trigger = workflowTriggerWord(cwd);
	if (trigger) sources.push(triggerPattern(trigger));
	const user = userHighlightPattern();
	if (user) sources.push(user);

	const re = new RegExp(sources.join("|"), "giu");
	highlightCache = { key, re };
	return re;
}

export default function (pi: ExtensionAPI) {
	// saved level of the turn that carried a keyword, restored on settle
	let baseline: string | undefined;

	pi.on("input", async (event, ctx) => {
		if (event.source === "extension") return { action: "continue" };

		const level = KEYWORD_LEVELS.find(([re]) => re.test(event.text))?.[1];
		if (!level) return { action: "continue" };

		const previous = pi.getThinkingLevel();
		pi.setThinkingLevel(level);
		// report the effective level, since the model may clamp it
		const boosted = pi.getThinkingLevel();

		const stripped = event.text.replace(STRIP, " ").trim();
		if (!stripped) {
			ctx.ui.notify(`thinking pinned to ${boosted}`, "info");
			return { action: "handled" };
		}

		if (baseline === undefined) baseline = previous;
		ctx.ui.notify(`thinking ${previous} -> ${boosted}`, "info");
		return { action: "transform", text: stripped };
	});

	pi.on("agent_settled", async () => {
		if (baseline === undefined) return;
		pi.setThinkingLevel(baseline);
		baseline = undefined;
	});

	pi.on("session_start", (_event, ctx) => {
		const cwd = ctx.cwd;
		class KeywordHighlightEditor extends CustomEditor {
			render(width: number): string[] {
				const lines = super.render(width);
				const re = highlightRegex(cwd);
				if (!re) return lines;
				return lines.map((line) => line.replace(re, (m) => ctx.ui.theme.fg("accent", m)));
			}
		}
		ctx.ui.setEditorComponent(
			(tui: TUI, theme: EditorTheme, kb: KeybindingsManager) =>
				new KeywordHighlightEditor(tui, theme, kb),
		);
	});
}
