/**
 * Blocks bash commands that walk the filesystem from `/` or `/mnt` for the
 * beam-free worker (opt-in via pi's `-e` flag, not auto-discovered).
 *
 * A `find / -name x` crosses the WSL-mounted Windows drives and the Nix store
 * and runs for minutes. The rule is intentionally narrow: only the tools that
 * recursively walk (find, fd, grep -r/-R, rg, du, ls -R, tree) starting at
 * `/`, `/mnt`, `/mnt/c` or `/mnt/d` are blocked - the same command pointed at
 * the working tree, the home directory or /tmp runs as usual.
 */

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const ROOTS = new Set(["/", "/mnt", "/mnt/c", "/mnt/d"]);
const WALKERS = new Set(["find", "fd", "rg", "du", "tree"]);

export const REASON =
	"searching from `/` crosses the Windows drives and the Nix store and takes minutes; search the working tree, the home directory or the paths the brief names";

/** split a command line on ; && || and | while respecting quotes */
export function splitSegments(command: string): string[] {
	const segments: string[] = [];
	let current = "";
	let single = false;
	let double = false;
	for (let i = 0; i < command.length; i++) {
		const ch = command[i];
		if (single) {
			if (ch === "'") single = false;
			current += ch;
			continue;
		}
		if (double) {
			if (ch === '"') double = false;
			current += ch;
			continue;
		}
		if (ch === "'") {
			single = true;
			current += ch;
			continue;
		}
		if (ch === '"') {
			double = true;
			current += ch;
			continue;
		}
		if (ch === ";") {
			segments.push(current);
			current = "";
			continue;
		}
		if (ch === "&" && command[i + 1] === "&") {
			segments.push(current);
			current = "";
			i++;
			continue;
		}
		if (ch === "|") {
			segments.push(current);
			current = "";
			if (command[i + 1] === "|") i++;
			continue;
		}
		current += ch;
	}
	segments.push(current);
	return segments;
}

/** tokenise one segment respecting quotes */
export function tokenise(segment: string): string[] {
	const tokens: string[] = [];
	let current = "";
	let single = false;
	let double = false;
	let started = false;
	for (const ch of segment) {
		if (single) {
			if (ch === "'") {
				single = false;
			} else {
				current += ch;
			}
			continue;
		}
		if (double) {
			if (ch === '"') {
				double = false;
			} else {
				current += ch;
			}
			continue;
		}
		if (ch === "'") {
			single = true;
			started = true;
			continue;
		}
		if (ch === '"') {
			double = true;
			started = true;
			continue;
		}
		if (ch === " " || ch === "\t" || ch === "\n") {
			if (started || current) tokens.push(current);
			current = "";
			started = false;
			continue;
		}
		current += ch;
		started = true;
	}
	if (started || current) tokens.push(current);
	return tokens;
}

function unquote(token: string): string {
	if (
		(token.startsWith('"') && token.endsWith('"') && token.length > 1) ||
		(token.startsWith("'") && token.endsWith("'") && token.length > 1)
	) {
		return token.slice(1, -1);
	}
	return token;
}

function isRootPath(token: string): boolean {
	// only the exact roots - the unpacked game builds live under /mnt/d/ and
	// every RE worker searches there, so subtree paths stay free
	const path = unquote(token).replace(/\/+$/, "") || "/";
	return ROOTS.has(path);
}

/** reason when the command walks the tree from / or /mnt, else undefined */
export function blocksRootScan(command: string): string | undefined {
	for (const raw of splitSegments(command)) {
		let tokens = tokenise(raw);
		if (tokens.length === 0) continue;
		if (tokens[0] === "rtk") tokens = tokens.slice(1);
		if (tokens.length === 0) continue;
		const tool = tokens[0];
		if (tool === "grep") {
			const recursive = tokens.some((t) => t === "-r" || t === "-R");
			if (!recursive) continue;
			const paths = tokens.slice(1).filter((t) => !t.startsWith("-"));
			if (paths.some(isRootPath)) return REASON;
			continue;
		}
		if (tool === "ls") {
			if (!tokens.some((t) => t === "-R")) continue;
			const paths = tokens.slice(1).filter((t) => !t.startsWith("-"));
			if (paths.some(isRootPath)) return REASON;
			continue;
		}
		if (!WALKERS.has(tool)) continue;
		if (tool === "find") {
			// the start path is the first argument that is not an option or a
			// predicate keyword; find with no start path defaults to the cwd
			const start = tokens.slice(1).find((t) => !t.startsWith("-") && !["!", "(", ")"].includes(t));
			if (start && isRootPath(start)) return REASON;
			continue;
		}
		// fd, rg, du, tree: any bare argument naming a root path is a walk from it
		const bare = tokens.slice(1).filter((t) => !t.startsWith("-"));
		if (bare.some(isRootPath)) return REASON;
	}
	return undefined;
}

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event) => {
		if (event.toolName !== "bash") return undefined;
		const command = event.input.command as string;
		if (!command?.trim()) return undefined;
		const reason = blocksRootScan(command);
		return reason ? { block: true, reason } : undefined;
	});
}
