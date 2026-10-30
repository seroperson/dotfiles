import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { existsSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";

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

// started in a subdirectory, cwd holds neither .mcp.json nor .claude, so every server
// Claude Code has for this repo goes missing; the git root is where both live.
// A linked worktree's .git is a file into the main repo, where pi loads .pi/mcp.json
// from - stopping at the worktree would miss it and collide with its server names
const projectRoot = (dir: string): string => {
  const home = homedir();
  let current = dir;
  while (current !== home && current !== dirname(current)) {
    const git = join(current, ".git");
    if (existsSync(git)) {
      if (!statSync(git).isDirectory()) {
        const raw = readFileSync(git, "utf8").match(/^gitdir: (.+)$/m)?.[1];
        if (raw) {
          const gitdir = raw.startsWith("/") ? raw : join(current, raw);
          const main = gitdir.match(/^(.+\/\.git)\/worktrees\/[^/]+$/)?.[1];
          if (main) return dirname(main);
        }
      }
      return current;
    }
    current = dirname(current);
  }
  return dir;
};

export default function (pi: ExtensionAPI) {
  const cwd = process.cwd();
  const root = projectRoot(cwd);
  // pi resolves its own mcp.json servers with higher precedence and warns about the shadowed duplicate
  const piNative = new Set(
    [join(homedir(), ".pi", "mcp.json"), join(root, ".pi", "mcp.json")].flatMap((file) =>
      Object.keys(readJson(file).mcpServers ?? {}),
    ),
  );

  const claudeJson = readJson(join(homedir(), ".claude.json"));
  // Claude Code keys projects by the directory it was launched in, which need not be the root
  const local: Json = claudeJson.projects?.[cwd] ?? claudeJson.projects?.[root] ?? {};
  const settings = [
    readJson(join(homedir(), ".claude", "settings.json")),
    readJson(join(root, ".claude", "settings.json")),
    readJson(join(root, ".claude", "settings.local.json")),
    local,
  ];
  const listed = (key: string) =>
    new Set<string>(settings.flatMap((s) => (Array.isArray(s[key]) ? s[key] : [])));
  const approveAll = settings.some((s) => s.enableAllProjectMcpServers === true);
  const approved = listed("enabledMcpjsonServers");
  const rejected = listed("disabledMcpjsonServers");
  const disabled = listed("disabledMcpServers");

  const isApproved = (name: string) => !rejected.has(name) && (approveAll || approved.has(name));
  const project = Object.entries<Json>(readJson(join(root, ".mcp.json")).mcpServers ?? {});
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
