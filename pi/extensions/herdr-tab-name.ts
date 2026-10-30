/**
 * Labels the herdr sidebar row (and a fresh tab) after the session's first
 * user message.
 *
 * Claude Code publishes its own auto-generated session titles
 * (copied to the tab by claude/hooks/herdr-tab-name.sh); pi has no session
 * titles, so without this its tabs stay on the
 * workspace/cwd name. Deterministic - the first prompt names the session, no
 * model call. The label is reported as the pane title, which the sidebar's
 * `pane` token shows; the first agent in a fresh tab also claims the tab
 * label. Renames once per session: later turns describe follow-ups, and a
 * manual prefix+shift+r rename must win. A /name outranks both: it
 * re-renames the same surface live and survives /resume, and clearing it
 * restores the first-prompt label. A git worktree outranks everything.
 */

import { execFile, execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { basename } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const MAX_LABEL = 40;

function firstUserText(sessionFile: string): string | undefined {
	for (const line of readFileSync(sessionFile, "utf8").split("\n")) {
		if (!line) continue;
		try {
			const record = JSON.parse(line);
			const message = record?.type === "message" ? record?.message : undefined;
			if (message?.role !== "user") continue;
			const text = (Array.isArray(message.content) ? message.content : [])
				.filter((part) => part?.type === "text")
				.map((part) => part?.text)
				.join(" ");
			if (text.trim()) return text;
		} catch {
			// partial trailing line while the session file is being written
		}
	}
	return undefined;
}

function worktreeName(cwd: string): string | undefined {
	try {
		const [dir, common, top] = execFileSync(
			"git",
			["-C", cwd, "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir", "--show-toplevel"],
			{ encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], timeout: 2000 },
		).split("\n");
		return top && dir !== common ? basename(top) : undefined;
	} catch {
		// not a git checkout
		return undefined;
	}
}

function toLabel(text: string): string {
	let label = text
		// a key pasted into the prompt must not end up in a visible tab label
		.replace(/(sk-[A-Za-z0-9_-]{8,}|ghp_[A-Za-z0-9]{16,}|Bearer\s+[A-Za-z0-9._-]{16,})/g, "•")
		.split(homedir())
		.join("~")
		.replace(/\s+/g, " ")
		.trim()
		.slice(0, MAX_LABEL);
	if (label.length === MAX_LABEL) {
		// cut at a word boundary unless the tail is one long token
		const cut = label.lastIndexOf(" ");
		if (cut > 20) label = label.slice(0, cut);
	}
	return label;
}

export default function (pi: ExtensionAPI) {
	const paneId = process.env.HERDR_PANE_ID;
	const tabId = process.env.HERDR_TAB_ID;
	// same gate as herdr's own pi integration: headless modes have no pane
	if (process.env.HERDR_ENV !== "1" || !paneId) return;

	// herdr attributes pane metadata per agent kind; omp shares this file with
	// pi and is told apart by a host API pi does not carry
	const agentKind =
		typeof (pi as unknown as { getServiceTiers?: unknown }).getServiceTiers === "function" ? "omp" : "pi";
	const isOmp = agentKind === "omp";

	const worktree = worktreeName(process.cwd());
	let tui = false;
	let renamed = false;
	let claimedTab = false;
	let named = false;
	let sessionFile: string | undefined;
	let lastName: string | undefined;
	let watchingNames = false;

	const sessionName = () => {
		const name = pi.getSessionName();
		if (typeof name !== "string") return undefined;
		// control bytes survive /name via scripting and would corrupt the label
		const text = name.replace(/[\u0000-\u001f\u007f\s]+/g, " ").trim();
		return text || undefined;
	};

	const applyLabel = (text: string) => {
		const label = worktree ?? text;
		execFile(
			"herdr",
			["pane", "report-metadata", paneId, "--source", "herdr-tab-name", "--agent", agentKind, "--title", label],
			() => {},
		);
		if (!tabId) return;
		if (claimedTab) {
			execFile("herdr", ["tab", "rename", tabId, label], () => {});
			return;
		}
		execFile("herdr", ["tab", "get", tabId], (_error, stdout) => {
			let tab: any;
			try {
				tab = JSON.parse(stdout)?.result?.tab;
			} catch {
				return;
			}
			// a fresh tab's default label is its ordinal in the workspace ("3"),
			// not its public number - any purely numeric label is a default one
			if (!tab?.label || /^[0-9]+$/.test(tab.label)) {
				claimedTab = true;
				execFile("herdr", ["tab", "rename", tabId, label], () => {});
			}
		});
	};

	// the /name label rides ahead of the first-prompt one; clearing it falls
	// back to that label, recomputed from the session file
	const publishName = (ctx?: ExtensionContext) => {
		const name = sessionName();
		if (name) {
			named = true;
			applyLabel(toLabel(name));
			return;
		}
		if (!named) return;
		named = false;
		const file = ctx?.sessionManager?.getSessionFile?.();
		if (typeof file !== "string") return;
		try {
			const text = firstUserText(file);
			// no prompts yet: nothing to restore, the next settle names it
			if (text) applyLabel(toLabel(text));
		} catch {
			// unreadable session file: keep the current label
		}
	};

	const publishOmpName = () => {
		const name = sessionName();
		if (!name) return false;
		named = true;
		if (name !== lastName) {
			lastName = name;
			renamed = true;
			applyLabel(toLabel(name));
		}
		return true;
	};

	pi.on("session_start", (_event, ctx) => {
		if (ctx?.mode === "tui") tui = true;
		const file = ctx?.sessionManager?.getSessionFile?.();
		if (typeof file === "string") sessionFile = file;
		// a named session keeps its label across /resume
		if (tui && sessionName()) publishName(ctx);
		if (!isOmp || !tui || watchingNames) return;
		// omp announces /rename and generated titles to its session manager only, no extension event
		const manager = ctx.sessionManager as unknown as { onSessionNameChanged?: (cb: () => void) => unknown };
		watchingNames = typeof manager.onSessionNameChanged === "function";
		manager.onSessionNameChanged?.(publishOmpName);
	});

	pi.on("session_info_changed", (_event, ctx) => {
		if (tui) publishName(ctx);
	});

	pi.on("agent_settled", (_event, ctx) => {
		if (!tui || renamed || sessionName()) return;
		const file = ctx?.sessionManager?.getSessionFile?.();
		if (typeof file !== "string") return;
		try {
			const text = firstUserText(file);
			const label = text ? toLabel(text) : "";
			if (!label) return;
			renamed = true;
			applyLabel(label);
		} catch {
			// unreadable session file: keep the default label
		}
	});

	// omp never fires agent_settled or session_info_changed; agent_end is its
	// settle point, so first-prompt labels and /name renames ride it there
	pi.on("agent_end", () => {
		if (!isOmp || !tui || publishOmpName()) return;
		if (renamed || named) return;
		if (!sessionFile) return;
		try {
			const text = firstUserText(sessionFile);
			if (!text) return;
			renamed = true;
			applyLabel(toLabel(text));
		} catch {
			// unreadable session file: keep the default label
		}
	});
}
