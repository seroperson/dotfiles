import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

// pi's built-in MCP reads only its own mcp.json files, so Claude Code's servers are registered here

type Json = Record<string, any>;

const readJson = (file: string): Json => {
  try {
    const raw = JSON.parse(readFileSync(file, "utf8"));
    return raw && typeof raw === "object" ? raw : {};
  } catch {
    return {};
  }
};

export default function (pi: ExtensionAPI) {
  const cwd = process.cwd();
  const claudeJson = readJson(join(homedir(), ".claude.json"));
  const local: Json = claudeJson.projects?.[cwd] ?? {};
  const settings = [
    readJson(join(homedir(), ".claude", "settings.json")),
    readJson(join(cwd, ".claude", "settings.json")),
    readJson(join(cwd, ".claude", "settings.local.json")),
    local,
  ];
  const listed = (key: string) =>
    new Set<string>(settings.flatMap((s) => (Array.isArray(s[key]) ? s[key] : [])));
  const approveAll = settings.some((s) => s.enableAllProjectMcpServers === true);
  const approved = listed("enabledMcpjsonServers");
  const rejected = listed("disabledMcpjsonServers");
  const disabled = listed("disabledMcpServers");

  const isApproved = (name: string) => !rejected.has(name) && (approveAll || approved.has(name));
  const project = Object.entries<Json>(readJson(join(cwd, ".mcp.json")).mcpServers ?? {});
  // a cloned repo's .mcp.json must not start commands Claude Code was never allowed to run
  const pending = Object.fromEntries(
    project.filter(([name]) => !isApproved(name)).map(([name, def]) => [name, { ...def, enabled: false }]),
  );
  // Claude's precedence is local over project over user; unapproved project servers shadow nothing
  const servers: Json = {
    ...pending,
    ...claudeJson.mcpServers,
    ...Object.fromEntries(project.filter(([name]) => isApproved(name))),
    ...local.mcpServers,
  };

  const errors: string[] = [];
  for (const [name, def] of Object.entries(servers)) {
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
