/**
 * Location for omp's footer `status` segment: the linked git worktree name
 * when the session works inside one, the abbreviated cwd otherwise.
 *
 * omp's bash tool keeps no shell between calls and never moves the session
 * cwd, so an agent that enters a worktree (worktree-create's "cd there") only
 * gets there through each call's `cwd` or leading `cd`. The last bash call that
 * names a directory sets the location; calls without one keep it. Resume lands
 * on the session's recorded cwd whatever the launch dir, so a session that
 * belongs in a worktree has to be moved there with /move once.
 *
 * Pi loads this file too and must stay silent there - pi-starship already
 * renders both the path and the worktree - so the host is told apart by a
 * host API pi does not carry (a session-store path sniff fails for
 * cross-resumed sessions, which live in the other agent's store by design).
 */

import { execFileSync } from "node:child_process";
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { basename, resolve } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const MAX_LENGTH = 40;
// the glyphs omp's own path segment uses under the nerd symbol preset
const FOLDER = "\uf115";
const WORKTREE = "\uf0e8";
// the `cd <dir> && ...` prefix omp's bash tool lifts into cwd itself
const LEADING_CD = /^cd[ \t]+(?:"([^"]+)"|'([^']+)'|([^\s;&|<>"'`$()]+))[ \t]*&&/;

// a linked worktree's git-dir differs from the shared git-common-dir; the
// main checkout has them equal
function label(cwd: string): string {
	try {
		const [dir, common, top] = execFileSync(
			"git",
			["-C", cwd, "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir", "--show-toplevel"],
			{ encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], timeout: 2000 },
		).split("\n");
		if (top && dir !== common) return `${WORKTREE} ${basename(top)}`;
	} catch {
		// not a git checkout
	}
	const parts = cwd.replace(homedir(), "~").split("/");
	let short = parts.join("/");
	while (short.length > MAX_LENGTH && parts.length > 1) {
		parts.shift();
		short = "…/" + parts.join("/");
	}
	return `${FOLDER} ${short}`;
}

function bashDir(input: Record<string, unknown>, base: string): string | undefined {
	const cd = typeof input.command === "string" ? LEADING_CD.exec(input.command) : null;
	const dir = typeof input.cwd === "string" && input.cwd ? input.cwd : cd && (cd[1] ?? cd[2] ?? cd[3]);
	if (!dir) return undefined;
	const path = resolve(base, dir.replace(/^~(?=\/|$)/, homedir()));
	return existsSync(path) ? path : undefined;
}

export default function (pi: ExtensionAPI) {
	const isOmp = typeof (pi as unknown as { getServiceTiers?: unknown }).getServiceTiers === "function";
	if (!isOmp) return;

	let picked: { cwd: string; dir: string } | undefined;
	let last: string | undefined;
	let live: ExtensionContext | undefined;

	// ctx.cwd is a snapshot; the session manager follows /move and /wt
	const sessionCwd = (ctx: ExtensionContext) => ctx.sessionManager?.getCwd?.() ?? ctx.cwd ?? process.cwd();

	const publish = (ctx: ExtensionContext) => {
		const cwd = sessionCwd(ctx);
		// a dir picked before the session itself moved is stale
		const where = picked?.cwd === cwd ? picked.dir : cwd;
		if (where === last) return;
		last = where;
		ctx.ui.setStatus("location", label(where));
	};

	pi.on("session_start", (_event, ctx) => {
		picked = undefined;
		publish(ctx);
		if (!ctx.hasUI) return;
		const first = !live;
		live = ctx;
		// /move and /wt fire no extension event
		if (first) setInterval(() => live && publish(live), 1000).unref();
	});
	pi.on("tool_result", (event, ctx) => {
		if (event.toolName !== "bash") return;
		const cwd = sessionCwd(ctx);
		const dir = bashDir(event.input, cwd);
		if (!dir) return;
		picked = { cwd, dir };
		publish(ctx);
	});
}
