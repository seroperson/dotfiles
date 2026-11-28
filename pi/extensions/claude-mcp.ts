import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { join } from "node:path";
import { claudeServers, readJson, userHome } from "./lib/claude-mcp.ts";

// pi's built-in MCP reads only its own mcp.json files, so Claude Code's servers are registered here
export default function (pi: ExtensionAPI) {
	const { root, servers, disabled } = claudeServers(process.cwd());
	// pi resolves its own mcp.json servers with higher precedence and warns about the shadowed duplicate
	const piNative = new Set(
		[join(userHome(), ".pi", "agent", "mcp.json"), join(root, ".pi", "mcp.json")].flatMap((file) =>
			Object.keys(readJson(file).mcpServers ?? {}),
		),
	);

	const errors: string[] = [];
	for (const [name, def] of Object.entries(servers)) {
		if (piNative.has(name)) continue;
		try {
			pi.registerMcpServer(name, disabled.has(name) ? { ...def, enabled: false } : def);
		} catch (err) {
			errors.push(`${name}: ${err instanceof Error ? err.message : err}`);
		}
	}

	if (errors.length > 0) {
		pi.on("session_start", async (_event, ctx) => {
			ctx.ui.notify(`claude-mcp: skipped ${errors.join("; ")}`, "warning");
		});
	}
}
