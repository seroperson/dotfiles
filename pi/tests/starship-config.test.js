import { afterAll, beforeAll, expect, mock, spyOn, test } from "bun:test";
import { existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { spawnSync } from "node:child_process";
import { stripVTControlCharacters } from "node:util";
import zaiUsage from "../extensions/zai-usage.ts";

const dependencies = join(homedir(), ".pi/agent/npm/node_modules");
const installed = existsSync(join(dependencies, "@narumitw/pi-starship/package.json"));
const document = readFileSync(new URL("../pi-starship.toml", import.meta.url), "utf8");
let fixture;
let packageRoot;

function run(command, args) {
	const result = spawnSync(command, args, { encoding: "utf8", timeout: 30000 });
	if (result.status !== 0) throw new Error(`${command}: ${result.error ?? result.stderr + result.stdout}`);
	return result.stdout;
}

beforeAll(() => {
	if (!installed) return;
	fixture = mkdtempSync(join(tmpdir(), "pi-starship-package-"));
	const archive = join(fixture, "archive");
	packageRoot = join(fixture, "packages/@narumitw/pi-starship");
	mkdirSync(archive);
	mkdirSync(packageRoot, { recursive: true });
	const packed = JSON.parse(run("npm", ["pack", "https://registry.npmjs.org/@narumitw/pi-starship/-/pi-starship-0.68.0.tgz", "--offline", "--ignore-scripts", "--json", "--pack-destination", archive]));
	run("tar", ["-xzf", join(archive, packed[0].filename), "-C", packageRoot, "--strip-components=1"]);
	symlinkSync(dependencies, join(fixture, "node_modules"), "dir");
	const patch = fileURLToPath(new URL("../patches/@narumitw--pi-starship--managed-config.patch", import.meta.url));
	run("patch", ["-d", packageRoot, "-p1", "--batch", "--forward", "--fuzz=0", "-i", patch]);
	run("patch", ["-d", packageRoot, "-p1", "--batch", "--reverse", "--dry-run", "--fuzz=0", "-i", patch]);
});

afterAll(() => {
	if (fixture) rmSync(fixture, { recursive: true, force: true });
});

mock.module("@earendil-works/pi-tui", () => {
	const unused = () => { throw new Error("Configuration loading must not call Pi TUI"); };
	return { backgroundAnsi: unused, foregroundAnsi: unused, getCapabilities: () => ({ hyperlinks: false }), visibleWidth: (text) => stripVTControlCharacters(text).length, sliceByColumn: unused, Key: {}, matchesKey: unused, truncateToWidth: unused, wrapTextWithAnsi: unused };
});
mock.module("@earendil-works/pi-coding-agent", () => ({ withFileMutationQueue: async (_path, operation) => operation() }));
mock.module("@narumitw/pi-tui-kit", () => ({ runCustomInteraction: async () => ({ kind: "completed", value: { kind: "selected", value: "apply" } }) }));

for (const [entry, commandEntry] of [
	["src/config.ts", "src/command-configuration.ts"],
	["dist/chunks/chunk-4I2LLNPG.ts", "dist/chunks/chunk-M2TJDESG.ts"],
]) {
	test.skipIf(!installed)(`${entry} reads managed config without permitting symlink writes`, async () => {
		const config = await import(pathToFileURL(join(packageRoot, entry)).href);
		const root = mkdtempSync(join(tmpdir(), "pi-starship-"));
		try {
			const target = join(root, "managed.toml");
			const link = join(root, "pi-starship.toml");
			writeFileSync(target, document);
			symlinkSync(target, link);
			for (const path of [target, link]) {
				const loaded = config.loadStarshipConfig(path);
				expect(loaded.source).toBe("user");
				expect(loaded.settingsPath).toBe(path);
				expect(loaded.config.palette).toBe("catppuccin_mocha");
				expect(loaded.diagnostics).toEqual([]);
				expect(loaded.rawBytes.equals(Buffer.from(document))).toBe(true);
			}
			const loaded = config.loadStarshipConfig(link);
			expect(() => config.readConfigDocumentSnapshot(link)).toThrow("symbolic link");
			expect(() => config.assertConfigDocumentUnchanged(link, loaded)).toThrow("symbolic link");
			expect(() => config.atomicSaveConfigDocument(link, document, {}, loaded)).toThrow("symbolic link");
			expect(lstatSync(link).isSymbolicLink()).toBe(true);
			expect(readFileSync(target, "utf8")).toBe(document);
			const missing = config.loadStarshipConfig(join(root, "missing.toml"));
			expect(missing.source).toBe("built-in");
			expect(missing.diagnostics).toEqual([]);
		} finally {
			rmSync(root, { recursive: true, force: true });
		}
	});

	for (const changeDuringConfirmation of [false, true]) {
		test.skipIf(!installed)(`${commandEntry} ${changeDuringConfirmation ? "rejects concurrent changes" : "reloads managed config"}`, async () => {
			const config = await import(pathToFileURL(join(packageRoot, entry)).href);
			const { reloadConfiguration } = await import(pathToFileURL(join(packageRoot, commandEntry)).href);
			const root = mkdtempSync(join(tmpdir(), "pi-starship-reload-"));
			try {
				const target = join(root, "managed.toml");
				const link = join(root, "pi-starship.toml");
				writeFileSync(target, document);
				symlinkSync(target, link);
				let current = config.loadStarshipConfig(link);
				const previous = current;
				writeFileSync(target, `${document}\n`);
				const notices = [];
				let confirmed = false;
				const ctx = { ui: {
					notify: (message) => notices.push(message),
					confirm: async () => {
						confirmed = true;
						if (changeDuringConfirmation) writeFileSync(target, `${document}\n\n`);
						return true;
					},
				} };
				const owner = { signal: new AbortController().signal, isCurrent: () => true };
				const result = await reloadConfiguration(ctx, {
					settingsPath: link,
					getLoaded: () => current,
					apply: (loaded) => { current = loaded; },
					archive: () => ({ path: join(root, "unused-history.toml") }),
				}, owner);
				expect(confirmed).toBe(true);
				expect(result).toBe(changeDuringConfirmation ? "stay" : "applied");
				expect(readFileSync(target, "utf8")).toBe(`${document}${changeDuringConfirmation ? "\n\n" : "\n"}`);
				expect(current.rawDocument).toBe(changeDuringConfirmation ? previous.rawDocument : `${document}\n`);
				expect(notices.at(-1)).toContain(changeDuringConfirmation ? "blocked" : "reloaded and applied");
				expect(lstatSync(link).isSymbolicLink()).toBe(true);
			} finally {
				rmSync(root, { recursive: true, force: true });
			}
		});
	}
}

async function renderFooter(extensionStatuses, trueColor = true) {
	const { validateConfigDocument } = await import(pathToFileURL(join(packageRoot, "src/config.ts")).href);
	const { renderStatusline } = await import(pathToFileURL(join(packageRoot, "src/modules/render.ts")).href);
	const { config } = validateConfigDocument("pi-starship.toml", document);
	return renderStatusline(config, {
		cwd: "/home/example/hunt-re",
		homeDir: "/home/example",
		model: { provider: "zai", id: "glm-5.3-flash" },
		thinkingLevel: "high",
		turnCount: 1,
		activeTools: new Map(),
		isStreaming: false,
		contextUsage: { percent: 20.1 },
		tokenTotals: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, cost: 0 },
		usingSubscription: true,
		gitBranch: null,
		extensionStatuses,
		now: new Date("2026-11-10T00:00:00Z"),
	}, 240, trueColor).ansi;
}

test.skipIf(!installed)("quota publisher renders native lavender and mauve with a default-background cap", async () => {
	const originalKey = process.env.ZAI_API_KEY;
	process.env.ZAI_API_KEY = "test-key";
	const fetchQuota = spyOn(globalThis, "fetch").mockResolvedValue({
		ok: true,
		json: async () => ({ data: { limits: [
			{ type: "CREDIT_LIMIT", unit: 3, percentage: 1 },
			{ type: "CREDIT_LIMIT", unit: 6, percentage: 73 },
		] } }),
	});
	try {
		const handlers = new Map();
		const statuses = new Map([["session", "example-session"], ["zai-usage", "stale status"]]);
		zaiUsage({ on: (event, handler) => handlers.set(event, handler) });
		const ctx = { hasUI: true, model: { provider: "zai" }, ui: {
			setStatus: (key, value) => value === undefined ? statuses.delete(key) : statuses.set(key, value),
		} };
		handlers.get("session_start")({}, ctx);
		await new Promise((resolve) => setImmediate(resolve));
		const ansi = await renderFooter(statuses);
		expect(ansi).toContain("\x1b[38;2;17;17;27;48;2;180;190;254;1m 5h 1% ");
		expect(ansi).toContain("\x1b[38;2;17;17;27;48;2;203;166;247;1m wk 73% ");
		expect(ansi.endsWith("\x1b[38;2;203;166;247m\x1b[0m")).toBe(true);
		expect(statuses.has("zai-usage")).toBe(false);
		expect(statuses.get("zai-usage:5h")).toBe("5h 1%");
		expect(statuses.get("zai-usage:wk")).toBe("wk 73%");
		for (const value of statuses.values()) expect(value).not.toContain("\x1b");
		await handlers.get("model_select")({}, { ...ctx, model: { provider: "other" } });
		expect([...statuses.keys()]).toEqual(["session"]);
		expect(fetchQuota).toHaveBeenCalledTimes(1);
	} finally {
		fetchQuota.mockRestore();
		if (originalKey === undefined) delete process.env.ZAI_API_KEY;
		else process.env.ZAI_API_KEY = originalKey;
	}
});

for (const [name, quotas, cap] of [
	["both windows", [["zai-usage:5h", "5h 1%"], ["zai-usage:wk", "wk 73%"]], "203;166;247"],
	["rolling only", [["zai-usage:5h", "5h 1%"]], "180;190;254"],
	["weekly only", [["zai-usage:wk", "wk 73%"]], "203;166;247"],
	["no quota", [], "116;199;236"],
]) {
	test.skipIf(!installed)(`footer keeps native colors and cap with ${name}`, async () => {
		const statuses = new Map([...quotas, ["session", "example-session"]]);
		const ansi = await renderFooter(statuses);
		const text = stripVTControlCharacters(ansi);
		expect(ansi).toContain("\x1b[38;2;17;17;27;48;2;243;139;168;1m");
		expect(ansi.endsWith(`\x1b[38;2;${cap}m\x1b[0m`)).toBe(true);
		expect(text).toContain("example-session");
		for (const [, quota] of quotas) expect(text.split(quota)).toHaveLength(2);
		expect(text).not.toContain("🔌");
		const ansi256 = await renderFooter(statuses, false);
		expect(ansi256).not.toContain("38;2;");
		expect(ansi256).not.toContain("48;2;");
		expect(stripVTControlCharacters(ansi256)).toBe(text);
	});
}
