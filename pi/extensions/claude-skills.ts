/**
 * Loads per-project Claude Code skills into pi sessions.
 *
 * Global ~/.claude/skills is already wired through settings.json, but skills
 * at a repo's .claude/skills are not discovered by pi. The documented path
 * (".pi/settings.json" with a "skills" array) means one more file in every
 * repo, so this contributes the path through resources_discover instead.
 * Walks from cwd up to the git root, mirroring how pi itself discovers
 * .agents/skills - and how Claude Code resolves the project root - so pi
 * started in a subdirectory still finds the repo's skills.
 *
 * Note this bypasses pi's project-trust gate: skills are model instructions,
 * so they load from any cwd pi runs in, trusted or not.
 */

import { existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { homedir } from "node:os";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

function discover(dir: string): string[] {
	const home = homedir();
	const paths: string[] = [];
	let current: string | undefined = dir;
	while (current && current !== home && current !== dirname(current)) {
		const skills = join(current, ".claude", "skills");
		if (existsSync(skills)) paths.push(skills);
		// git root holds the project's .claude, no need to look past it
		if (existsSync(join(current, ".git"))) break;
		current = dirname(current);
	}
	return paths;
}

export default function (pi: ExtensionAPI) {
	pi.on("resources_discover", async (event) => {
		return { skillPaths: discover(event.cwd) };
	});
}
