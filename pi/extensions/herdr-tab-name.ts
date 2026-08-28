/**
 * Names the herdr tab or pane after the session's first user message.
 *
 * Claude Code and opencode publish their own auto-generated session titles
 * (copied to the tab by claude/hooks/herdr-tab-name.sh and the opencode
 * plugin); pi has no session titles, so without this its tabs stay on the
 * workspace/cwd name. Deterministic - the first prompt names the session, no
 * model call. One agent per tab claims the tab itself; when several agents
 * share a tab the first one took the tab label, so later ones name only
 * their own pane and every row in the agents sidebar stays distinct
 * (usagebar composes "Tab・Pane" from both labels). Renames once per
 * session: later turns describe follow-ups, and a manual prefix+shift+r
 * rename must win.
 */

import { execFile } from "node:child_process";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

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

	let tui = false;
	let renamed = false;

	pi.on("session_start", (_event, ctx) => {
		if (ctx?.mode === "tui") tui = true;
	});

	pi.on("agent_settled", (_event, ctx) => {
		if (!tui || renamed) return;
		const file = ctx?.sessionManager?.getSessionFile?.();
		if (typeof file !== "string") return;
		try {
			const text = firstUserText(file);
			const label = text ? toLabel(text) : "";
			if (!label) return;
			renamed = true;
			if (!tabId) {
				execFile("herdr", ["pane", "rename", paneId, label], () => {});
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
				const unclaimed = !tab?.label || /^[0-9]+$/.test(tab.label);
				const args = unclaimed
					? ["tab", "rename", tabId, label]
					: ["pane", "rename", paneId, label];
				execFile("herdr", args, () => {});
			});
		} catch {
			// unreadable session file: keep the default label
		}
	});
}
