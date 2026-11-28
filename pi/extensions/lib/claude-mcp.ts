import { existsSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";

type Json = Record<string, any>;

// read at call time so a swapped HOME takes effect, Bun keeps the first answer of homedir()
export const userHome = () => process.env.HOME ?? homedir();

export const readJson = (file: string): Json => {
	try {
		const raw = JSON.parse(readFileSync(file, "utf8"));
		return raw && typeof raw === "object" ? raw : {};
	} catch {
		return {};
	}
};

// started in a subdirectory, cwd holds neither .mcp.json nor .claude, so every server Claude Code has for this repo goes missing; the git root is where both live
// A linked worktree's .git is a file into the main repo, where pi loads .pi/mcp.json from - stopping at the worktree would miss it and collide with its server names
const projectRoot = (dir: string, home = userHome()): string => {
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

// Claude's precedence is local over project over user, and a cloned repo's .mcp.json must not start commands Claude Code was never allowed to run
export function claudeServers(cwd: string, home = userHome()) {
	const root = projectRoot(cwd, home);
	const claudeJson = readJson(join(home, ".claude.json"));
	// Claude Code keys projects by the directory it was launched in, which need not be the root
	const local: Json = claudeJson.projects?.[cwd] ?? claudeJson.projects?.[root] ?? {};
	const settings = [
		readJson(join(home, ".claude", "settings.json")),
		readJson(join(root, ".claude", "settings.json")),
		readJson(join(root, ".claude", "settings.local.json")),
		local,
	];
	const listed = (key: string) =>
		new Set<string>(settings.flatMap((s) => (Array.isArray(s[key]) ? s[key] : [])));
	const approveAll = settings.some((s) => s.enableAllProjectMcpServers === true);
	const approved = listed("enabledMcpjsonServers");
	const rejected = listed("disabledMcpjsonServers");
	const project = Object.entries<Json>(readJson(join(root, ".mcp.json")).mcpServers ?? {});
	const user: Json = claudeJson.mcpServers ?? {};
	const own: Json = local.mcpServers ?? {};
	const isApproved = (name: string) => !rejected.has(name) && (approveAll || approved.has(name));
	const servers: Json = {
		...Object.fromEntries(project),
		...user,
		...Object.fromEntries(project.filter(([name]) => isApproved(name))),
		...own,
	};
	const disabled = new Set([
		...listed("disabledMcpServers"),
		...project.map(([name]) => name).filter((name) => !isApproved(name) && !(name in user) && !(name in own)),
	]);
	// browser MCPs cost tool-schema tokens in every session, so they load per launch with BROWSER_MCP=1 on pi, omp and opencode
	if (process.env.BROWSER_MCP === "1") Object.assign(servers, readJson(join(home, ".dotfiles", "claude", "mcp-browser.json")).mcpServers ?? {});
	return { root, servers, disabled };
}

// OpenCode v2 reads MCP servers only from its own config, so its wrapper asks for the merged set as JSON
const opencodeServer = (spec: Json): Json =>
	"url" in spec
		? { type: "remote", url: spec.url, ...(spec.headers ? { headers: spec.headers } : {}) }
		: { type: "local", command: [spec.command, ...(spec.args ?? [])], ...(spec.env ? { environment: spec.env } : {}) };

if (import.meta.main && process.argv[2] === "--opencode") {
	const { servers, disabled } = claudeServers(process.argv[3] ?? process.cwd());
	if (Object.keys(servers).length === 0) process.exit(1);
	const config = JSON.parse(process.env.OPENCODE_CONFIG_CONTENT ?? "{}");
	const target = ((config.mcp ??= {}).servers ??= {});
	for (const [name, spec] of Object.entries<Json>(servers)) {
		target[name] = { ...opencodeServer(spec), ...(disabled.has(name) ? { disabled: true } : {}) };
	}
	console.log(JSON.stringify(config));
}
