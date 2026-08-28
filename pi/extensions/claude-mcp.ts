import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

// Hosts pi-mcp-adapter in SDK mode so that Claude Code's user-scope project
// servers (~/.claude.json projects[cwd].mcpServers) are merged into the
// config. The other Claude scopes are covered without this extension:
// project-scope .mcp.json files and the claude-code import for the global
// mcpServers are both read by the adapter's own config loader
//
// The package entry in settings.json must keep "extensions": [], otherwise
// its default export would start a second adapter and both would register
// competing mcp tools. registerMcpServer cannot bridge this from outside:
// pi gives every extension its own ExtensionAPI, and the adapter keys its
// registrar map by the instance it was installed with

type ServerDef = {
  command?: string;
  args?: string[];
  env?: Record<string, string>;
  url?: string;
  headers?: Record<string, string>;
  type?: string;
};

type McpConfig = {
  mcpServers: Record<string, Record<string, unknown>>;
  settings?: Record<string, unknown>;
};

type McpStatusSnapshot = {
  servers: Array<{ name: string; status: string; disabled: boolean }>;
};

const packageFile = (file: string) =>
  join(homedir(), ".pi", "agent", "npm", "node_modules", "pi-mcp-adapter", file);

const readProjectServers = (cwd: string): Record<string, ServerDef> => {
  const file = join(homedir(), ".claude.json");
  try {
    const raw = JSON.parse(readFileSync(file, "utf8"));
    const servers = raw?.projects?.[cwd]?.mcpServers;
    if (servers && typeof servers === "object" && !Array.isArray(servers)) {
      return servers;
    }
  } catch {
    // unreadable or malformed ~/.claude.json, nothing to bridge
  }
  return {};
};

// Claude tags remote servers with type sse/http, the adapter wants
// httpTransport instead; stdio entries already share the same shape
const toDefinition = (def: ServerDef): Record<string, unknown> | undefined => {
  if (def.command) {
    return { command: def.command, args: def.args, env: def.env };
  }
  if (def.url) {
    if (def.type === "sse") {
      return { url: def.url, headers: def.headers, httpTransport: "sse" };
    }
    return { url: def.url, headers: def.headers };
  }
  return undefined;
};

export default async function (pi: ExtensionAPI) {
  let createMcpAdapter: (options: { config: McpConfig }) => (pi: ExtensionAPI) => void;
  let loadMcpConfig: (overridePath?: string, cwd?: string) => McpConfig;
  let statusEvent: string;
  try {
    const index = (await import(packageFile("index.ts"))) as {
      createMcpAdapter: (options: { config: McpConfig }) => (pi: ExtensionAPI) => void;
      MCP_STATUS_EVENT: string;
    };
    const configModule = (await import(packageFile("config.ts"))) as {
      loadMcpConfig: (overridePath?: string, cwd?: string) => McpConfig;
    };
    createMcpAdapter = index.createMcpAdapter;
    loadMcpConfig = configModule.loadMcpConfig;
    statusEvent = index.MCP_STATUS_EVENT;
  } catch (err) {
    pi.on("session_start", async (_event, ctx) => {
      ctx.ui.notify(`claude-mcp: pi-mcp-adapter unavailable: ${err}`, "error");
    });
    return;
  }

  const cwd = process.cwd();
  const config = loadMcpConfig(undefined, cwd);
  for (const [name, def] of Object.entries(readProjectServers(cwd))) {
    // standard sources (mcp.json, .mcp.json, pi overrides) keep precedence
    // over Claude's user scope
    if (name in config.mcpServers) continue;
    const definition = toDefinition(def);
    if (definition) {
      config.mcpServers[name] = definition;
    }
  }

  // the adapter paints its footer status with the theme accent color, which
  // clashes with the starship segment background and hides the emoji from
  // pi-starship's icon detection (doubled plug). Own the footer instead:
  // plain text under the same "mcp" key, styled by whatever renders it
  config.settings = { ...(config.settings ?? {}), mcpFooterStatus: "off" };

  let ui: ExtensionContext["ui"] | undefined;
  pi.on("session_start", async (_event, ctx) => {
    ui = ctx.ui;
  });
  pi.on("session_shutdown", async () => {
    ui = undefined;
  });

  pi.events.on(statusEvent, (snapshot: McpStatusSnapshot) => {
    if (!ui) return;
    const enabled = snapshot.servers.filter((s) => !s.disabled);
    if (enabled.length === 0) {
      ui.setStatus("mcp", undefined);
      return;
    }
    const label = enabled.length === 1 ? "server" : "servers";
    const failed = enabled.filter((s) => s.status === "failed").length;
    const auth = enabled.filter((s) => s.status === "needs-auth").length;
    let text = `${enabled.length} ${label} enabled`;
    if (failed > 0) text += `, ${failed} failed`;
    if (auth > 0) text += `, ${auth} needs auth`;
    ui.setStatus("mcp", `MCP: ${text}`);
  });

  createMcpAdapter({ config })(pi);
}
