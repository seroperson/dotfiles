/**
 * One-step import and resume from Claude Code.
 *
 * /import-claude only converts a Claude session into a pi session file and
 * then sends the user to /resume to pick it up by hand. This registers
 * /import-claude-resume, which delegates to that command unchanged (same
 * resolution, flags and autocomplete, including the local patches) and
 * switchSession()s straight to the file it just wrote, so the imported
 * conversation continues immediately
 *
 * The package module is imported by absolute path under $HOME: this file is
 * reached through the nix-store symlink chain, so a relative hop to
 * ../npm/node_modules would resolve inside the store and miss the package
 */

import { existsSync, readdirSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI, ExtensionCommandContext } from "@earendil-works/pi-coding-agent";

type ImportCommand = {
	handler: (args: string, ctx: ExtensionCommandContext) => Promise<void>;
	getArgumentCompletions?: (prefix: string) => Array<{ value: string; label: string }> | null;
};

async function captureImportCommand(): Promise<ImportCommand | undefined> {
	// invoke the package factory against a stub api so only the command object
	// is captured - registering it here again would duplicate /import-claude
	let command: ImportCommand | undefined;
	const modulePath = join(
		homedir(),
		".pi",
		"agent",
		"npm",
		"node_modules",
		"pi-import-claude-history",
		"src",
		"claude-import.ts",
	);
	if (!existsSync(modulePath)) return undefined;
	try {
		const { default: factory } = await import(modulePath) as {
			default: (pi: { registerCommand: (name: string, command: ImportCommand) => void }) => void;
		};
		factory({
			registerCommand: (_name, registered) => {
				command = registered;
			},
		});
	} catch {
		return undefined;
	}
	return command;
}

function sessionFiles(): Set<string> {
	const base = join(homedir(), ".pi", "agent", "sessions");
	const found = new Set<string>();
	let dirs: string[];
	try {
		dirs = readdirSync(base);
	} catch {
		return found;
	}
	for (const dir of dirs) {
		try {
			for (const file of readdirSync(join(base, dir))) {
				if (file.endsWith(".jsonl")) found.add(join(base, dir, file));
			}
		} catch {
			// project dirs only, plain files hold no sessions
		}
	}
	return found;
}

export default async function (pi: ExtensionAPI) {
	const importCommand = await captureImportCommand();

	pi.registerCommand("import-claude-resume", {
		description: importCommand
			? "Import a Claude Code session and switch to it in one step"
			: "Import and resume a Claude session (needs pi-import-claude-history)",
		getArgumentCompletions: importCommand?.getArgumentCompletions,
		handler: async (args, ctx) => {
			if (!importCommand) {
				ctx.ui.notify("/import-claude-resume requires the pi-import-claude-history package", "error");
				return;
			}
			const before = sessionFiles();
			await importCommand.handler(args, ctx);
			// no fresh file means the import failed or found no turns, and it
			// has already said so through notify
			const fresh = [...sessionFiles()].filter((file) => !before.has(file));
			if (fresh.length === 0) return;
			// filenames open with the import timestamp, so last sort key is newest
			const imported = fresh.sort().at(-1)!;
			await ctx.switchSession(imported);
		},
	});
}
