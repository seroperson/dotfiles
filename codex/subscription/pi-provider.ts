import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { createRequire } from "node:module";
import { homedir } from "node:os";
import { resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import registerProvider from "./provider.ts";

export default function (pi: ExtensionAPI) {
	registerProvider(pi);
	const agentDir = (process.env.PI_CODING_AGENT_DIR || "~/.pi/agent")
		.replace(/^~(?=\/|$)/, homedir());
	const require = createRequire(resolve(agentDir, "npm", "package.json"));
	let entry: string;
	try {
		entry = require.resolve("pi-subagents/required-child-extensions");
	} catch (error) {
		if ((error as NodeJS.ErrnoException).code === "MODULE_NOT_FOUND") return;
		throw error;
	}

	let registration: { dispose(): void } | undefined;
	pi.on("session_start", async (_event, ctx) => {
		const { registerRequiredChildExtensions } = await import(pathToFileURL(entry).href);
		// Detached children do not load the parent's command-line extensions
		registration = registerRequiredChildExtensions({
			sessionId: ctx.sessionManager.getSessionId(),
			extensions: [
				{ id: "codex-subscription", path: fileURLToPath(new URL("./provider.ts", import.meta.url)) },
			],
		});
	});
	pi.on("session_shutdown", () => registration?.dispose());
}
