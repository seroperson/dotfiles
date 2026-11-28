import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { executionCwd } from "./lib/execution-cwd.ts";
import { guard, type Tool } from "./lib/claude-hooks.ts";

const TOOLS: Tool[] = ["bash", "edit", "write"];

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event, ctx) => {
		if (!TOOLS.includes(event.toolName as Tool)) return;
		try {
			// omp's bash tool takes a cwd of its own, so it is told apart by its service-tier API rather than by a change_dir tool
			const omp = typeof (pi as unknown as { getServiceTiers?: unknown }).getServiceTiers === "function";
			const nativeDirectory = omp || pi.getActiveTools?.().includes("change_dir") === true;
			const input = event.input as Record<string, unknown>;
			const { reason, command } = await guard(event.toolName as Tool, input, executionCwd(pi, ctx, input), nativeDirectory);
			if (reason) return { block: true, reason };
			if (command && command !== input.command) event.input.command = command;
		} catch (error) {
			return { block: true, reason: error instanceof Error ? error.message : String(error) };
		}
	});
}
