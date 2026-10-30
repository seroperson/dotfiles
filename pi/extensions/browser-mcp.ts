import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

// browser MCPs cost tool-schema tokens in every session, so they are opt-in
// per launch: BROWSER_MCP=1 pi / BROWSER_MCP=1 omp; claude gates the same
// file through `claude --mcp-config ~/.dotfiles/claude/mcp-browser.json`
// no type imports: this file loads in both pi and omp runtimes
const FILE = join(homedir(), ".dotfiles", "claude", "mcp-browser.json");

export default function (pi) {
  if (process.env.BROWSER_MCP !== "1") return;

  let servers = {};
  const errors = [];
  try {
    servers = JSON.parse(readFileSync(FILE, "utf8")).mcpServers ?? {};
  } catch (err) {
    errors.push(`read ${FILE}: ${err instanceof Error ? err.message : String(err)}`);
  }

  const mine = [];
  for (const [name, def] of Object.entries(servers)) {
    try {
      pi.registerMcpServer(name, def);
      mine.push(name);
    } catch (err) {
      errors.push(`${name}: ${err instanceof Error ? err.message : String(err)}`);
    }
  }

  // a host that already ships the same server (pi's chrome_devtools from
  // pi-browser-use) wins, so gated pi sessions keep a single browser surface
  pi.on("session_start", async () => {
    let names;
    try {
      const listed = pi.getMcpServers();
      names = (Array.isArray(listed) ? listed : Object.keys(listed ?? {})).map(
        (s) => (typeof s === "string" ? s : (s && s.name) || ""),
      );
    } catch {
      return;
    }
    for (const name of mine) {
      const target = name.replace(/-/g, "_");
      if (names.some((n) => n && n !== name && n.replace(/-/g, "_") === target)) {
        try {
          pi.unregisterMcpServer(name);
        } catch {}
      }
    }
  });
}
