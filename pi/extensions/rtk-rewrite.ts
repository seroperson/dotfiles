/**
 * Routes pi's bash tool calls through rtk (Rust Token Killer).
 *
 * Claude Code gets this via its PreToolUse hook (`rtk hook claude`); pi has no
 * hook mechanism, but `tool_call` input is mutable, so this asks rtk's own
 * dry-run resolver (`rtk hook check`) whether a rewrite applies and mutates
 * the command in place. The rewrite rules stay in rtk - single source of
 * truth - and the resolver itself decides pipes, compounds and commands that
 * are already routed through rtk. Only single-line commands are checked: the
 * resolver stops at the first newline, so multi-line scripts pass through
 * untouched (same as the Claude Code hook). If rtk is missing or slow to
 * answer, the command runs unmodified.
 */

import { execFile } from "node:child_process";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const TIMEOUT_MS = 2000;

function resolve(command: string): Promise<string | undefined> {
	return new Promise((done) => {
		execFile("rtk", ["hook", "check", command], { timeout: TIMEOUT_MS }, (error, stdout) => {
			// exit 0 + stdout = the rewritten command; exit 1 = "No rewrite for:"
			done(error ? undefined : stdout.trim() || undefined);
		});
	});
}

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event) => {
		// duck-typed: event.input is { command } for the bash tool
		if (event.toolName !== "bash") return;
		const original = event.input.command as string;
		if (!original?.trim() || original.includes("\n")) return;
		const rewritten = await resolve(original);
		if (rewritten && rewritten !== original) {
			event.input.command = rewritten;
		}
	});
}
