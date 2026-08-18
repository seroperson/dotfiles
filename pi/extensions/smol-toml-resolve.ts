/**
 * Makes `require("smol-toml")` resolvable for @narumitw/pi-starship.
 *
 * pi ships as a `bun build --compile` binary, and compiled Bun binaries never
 * touch disk for bare specifiers - only absolute paths resolve. pi-starship
 * loads its TOML parser lazily through `createRequire(import.meta.url)` in
 * src/config.ts, so every pi-starship.toml read fails with
 * "Unable to parse TOML: ResolveMessage: Cannot find package 'smol-toml'" and
 * the footer silently falls back to the built-in preset.
 *
 * Mapping that one specifier to its real file is enough. Drop this once
 * pi-starship imports smol-toml statically - static imports resolve fine even
 * in the compiled runtime.
 */

import { readFileSync } from "node:fs";
import Module from "node:module";
import { homedir } from "node:os";
import { join } from "node:path";

const root = join(homedir(), ".pi/agent/npm/node_modules/smol-toml");

try {
  const pkg = JSON.parse(readFileSync(join(root, "package.json"), "utf8"));
  const entry = join(root, pkg.exports?.require ?? pkg.main);
  const module = Module as unknown as {
    _resolveFilename: (request: string, ...rest: unknown[]) => string;
  };
  const original = module._resolveFilename;
  module._resolveFilename = function (request: string, ...rest: unknown[]) {
    return request === "smol-toml" ? entry : original.call(this, request, ...rest);
  };
} catch {
  // smol-toml is not installed, so pi-starship is not in use either
}

export default function () {}
