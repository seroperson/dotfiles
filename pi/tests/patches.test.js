import { expect, test } from "bun:test";
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { spawnSync } from "node:child_process";

const apply = fileURLToPath(new URL("../patches/apply.sh", import.meta.url));

for (const [name, packagePath] of [
	["example--fix.patch", "example"],
	["@example--extension--fix.patch", "@example/extension"],
]) {
	test(`applies ${name} to ${packagePath} idempotently`, () => {
		const root = mkdtempSync(join(tmpdir(), "pi-patches-"));
		try {
			const packages = join(root, "node_modules");
			const patches = join(root, "patches");
			const source = join(packages, packagePath, "source.txt");
			mkdirSync(dirname(source), { recursive: true });
			mkdirSync(patches);
			writeFileSync(source, "before\n");
			writeFileSync(join(patches, name), "--- a/source.txt\n+++ b/source.txt\n@@ -1 +1 @@\n-before\n+after\n");
			for (let run = 0; run < 2; run++) {
				const result = spawnSync("bash", [apply, packages, patches], { encoding: "utf8" });
				expect(result.status).toBe(0);
				expect(result.stderr).toBe("");
				expect(readFileSync(source, "utf8")).toBe("after\n");
			}
		} finally {
			rmSync(root, { recursive: true, force: true });
		}
	});
}
