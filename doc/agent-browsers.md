# Agent browsers for pi: bladebro and camoufox

Researched 2026-11-25 against primary sources. Statements about this machine were probed
live from the WSL side; everything else links to the source that owns it.

## TL;DR

- Both browsers can be installed with nix and wired into pi through the seam
  `pi/extensions/lib/claude-mcp.ts` already uses: `pi.registerMcpServer(name, config)` behind
  `BROWSER_MCP=1`. Neither package is in nixpkgs at the pin (`release-26.05` /
  `nixos-unstable`).
  - bladebro: a prebuilt Rust binary, fits `nix/binaries.nix` `mkBinary` exactly like `omp`
    (`archive = false`, `libraries = [ stdenv.cc.cc.lib ]`). Hashes below are verified.
  - camoufox: no upstream nix support; the maintained community flake
    [maximoffua/camoufox-nix](https://github.com/maximoffua/camoufox-nix) packages the
    prebuilt browser, the Python launcher pre-wired to it, and a Cachix cache.
- "Log in with my Chrome" must not go through Chrome's cookie database. Windows Chrome 158
  protects cookies with App-Bound Encryption, and Chromium's own write-up says the only
  reason attackers could still read them was the remote debugging port, which it then
  locked down. The supported route is a live DevTools (CDP) session, where Chrome hands out
  decrypted cookies itself. Two designs work from this machine:
  1. Run `bladebro.exe` on Windows as pi's stdio MCP server and use its `clone` real-browser
     mode. The agent then drives a copy of your real Chrome profile, with your logins, in a
     window on your desktop. MCP stdio over WSL interop was verified byte-for-byte clean here.
  2. Keep both browsers inside WSL and bridge cookies: export them from Windows Chrome over
     CDP, then inject with `bladebro state set-cookie` or Playwright's `add_cookies`.
- Direct profile cloning into WSL (Linux bladebro importing `/mnt/c/.../User Data`) does not
  yield logins: the cookie file is copied verbatim and only Chrome on the same Windows user
  can decrypt it.

## This machine (probed)

| Fact | Value | How it was checked |
|---|---|---|
| WSL networking | `nat` (`.wslconfig` has `networkingMode=mirrored` commented out) | `wslinfo --networking-mode`, `C:\Users\pc\.wslconfig` |
| Windows loopback from WSL | unreachable (consequence of NAT) | `127.0.0.1:6000` refused |
| GUI apps | off: `guiApplications=false`, `/mnt/wslg` empty, `DISPLAY` unset | `.wslconfig`, `ls /mnt/wslg` |
| Windows Chrome | 158.0.8127.38, per-user at `C:\Users\pc\AppData\Local\Google\Chrome\Application\chrome.exe`, profile `Default` | directory listing |
| Node on Windows | not installed (no `node.exe`, no `%APPDATA%\npm`) | path probes |
| WSL interop stdio | stdin reaches the `.exe`, stdout returns unchanged, no CRLF translation | `powershell.exe [Console]::Out.Write([Console]::In.ReadToEnd())` round trip, `cmp` identical |
| nixpkgs pin | `chromium` 158.0.8127.36, `playwright-driver` 1.59.1, `python3Packages.playwright` 1.59.0, `python3Packages.browserforge` 1.2.4, `xvfb` 21.1.24, `xvfb-run`, `xfwm4` 4.20.0; no `bladebro`, no `camoufox` | `nix eval --inputs-from . nixpkgs#P.version` |
| Existing browser stack | `chrome-devtools-mcp` on a headless `chromium-cdp` wrapper (`claude/mcp-browser.json`), `pi` loads them only when `BROWSER_MCP=1`, set by the alias in `zsh/alias.zsh`, `claude --chrome` bridged to Windows Chrome through the Claude extension | `pi/pi`, `pi/extensions/lib/claude-mcp.ts`, `claude-enable-chrome-wsl.sh` |

## Bladebro

Sources: [README](https://github.com/dondai44423/bladebro),
[docs/setup.md](https://github.com/dondai44423/bladebro/blob/main/docs/setup.md),
[docs/browser-modes.md](https://github.com/dondai44423/bladebro/blob/main/docs/browser-modes.md),
[docs/configuration.md](https://github.com/dondai44423/bladebro/blob/main/docs/configuration.md),
[docs/tools.md](https://github.com/dondai44423/bladebro/blob/main/docs/tools.md),
[source `src/logins.rs`](https://github.com/dondai44423/bladebro/blob/main/src/logins.rs),
[source `src/browser/display.rs`](https://github.com/dondai44423/bladebro/blob/main/src/browser/display.rs),
[source `src/session_profile/copy.rs`](https://github.com/dondai44423/bladebro/blob/main/src/session_profile/copy.rs).

### What it is

- One Rust binary (crate `bladebro`, Apache-2.0, v4.8.4) that drives a Chromium-family
  browser over the DevTools protocol and exposes five MCP tools over stdio: `act`, `see`,
  `state`, `run`, `vision`. The same binary is a shell CLI; CLI and MCP share one local
  daemon, so tabs and page state persist across calls ([README](https://github.com/dondai44423/bladebro)).
- It is deliberately never headless by choice: on Linux with no `DISPLAY` it starts its own
  Xvfb ("Xvfb headful if available, headless fallback") and warns that the fallback has
  "reduced stealth" ([`launch.rs`](https://github.com/dondai44423/bladebro/blob/main/src/browser/launch.rs),
  [`display.rs`](https://github.com/dondai44423/bladebro/blob/main/src/browser/display.rs)).
- Two lanes. **Agent browser** (default): bladebro owns a dedicated persistent profile under
  its data root. **Your browser** (`bladebro rb on`): it uses an installed Chromium-family
  browser and a selected profile, with four modes: `auto`, `clone`, `profile`, `attach`
  ([browser-modes.md](https://github.com/dondai44423/bladebro/blob/main/docs/browser-modes.md)).
- Limits stated upstream: Chromium-family only, no cross-origin iframe content, no
  extension support, interactive challenges can end in a `blocked:` verdict.

### Nix install

Not in nixpkgs. Upstream ships prebuilt binaries on
[GitHub Releases](https://github.com/dondai44423/bladebro/releases) with `.sha256` sidecars
([setup.md](https://github.com/dondai44423/bladebro/blob/main/docs/setup.md)). The Linux x86_64
binary is glibc-dynamic (`ldd`: `libc`, `libdl`, `libm`, `libpthread`), so on NixOS it needs
`autoPatchelfHook`; on this Arch WSL it runs unpatched. It has no OpenSSL dependency
(rustls for the one HTTP call, plain `ws://` to the browser) and `build.rs` only stamps a git
SHA, so `rustPlatform.buildRustPackage` from the tag is the alternative if you prefer building.

Hashes computed from the downloaded assets and matched against the published sidecars:

| Asset | SRI hash |
|---|---|
| `bladebro-linux-x86_64` (8.6 MB) | `sha256-h0OdRjLxjSGvj+Ah0twGlXLhaIzvTah0oe6O+X9sQ2I=` |
| `bladebro-darwin-arm64` (7.3 MB) | `sha256-2yX978I3FmDpGsolsbIa7hKKtIcidAcVsZW+zMoZ/Qg=` |
| `bladebro-windows-x64.exe` (10 MB) | for the Windows side, verify with its `.sha256` at install time |

This is exactly the shape `mkBinary` in `nix/binaries.nix` already handles (see the `omp`
entry, which is also a bare binary with `stdenv.cc.cc.lib`):

```nix
bladebro = mkBinary {
  pname = "bladebro";
  version = "4.8.4";
  repository = "dondai44423/bladebro";
  archive = false;
  libraries = [ pkgs.stdenv.cc.cc.lib ];
  assets = {
    x86_64-linux = {
      name = "bladebro-linux-x86_64";
      hash = "sha256-h0OdRjLxjSGvj+Ah0twGlXLhaIzvTah0oe6O+X9sQ2I=";
    };
    aarch64-darwin = {
      name = "bladebro-darwin-arm64";
      hash = "sha256-2yX978I3FmDpGsolsbIa7hKKtIcidAcVsZW+zMoZ/Qg=";
    };
  };
};
```

Runtime needs, confirmed by running the binary's `doctor` here:

- A Chromium-family browser. It found `~/.nix-profile/bin/chromium` (nixpkgs 158) through
  PATH on its own; `CHROME_PATH` overrides ([configuration.md](https://github.com/dondai44423/bladebro/blob/main/docs/configuration.md)).
- `xvfb` and `xfwm4` on PATH, both in nixpkgs. `doctor` reported: "Xvfb (headful stealth)
  not found (headless fallback will be used)" and "Window manager xfwm4 not found ... pages
  see an Xvfb signature". Upstream's table says the same: "Ensure Xvfb and a supported
  window manager such as xfwm4 are installed". Wrap the binary so these are on its PATH
  (`writeShellApplication` or `symlinkJoin`), or add them to `home.packages`.
- Data root `~/.local/state/blade` on Linux (XDG default), overridable with `BLADE_HOME`;
  it holds cookies and session snapshots, so keep it private
  ([configuration.md](https://github.com/dondai44423/bladebro/blob/main/docs/configuration.md)).

### pi integration

- Upstream's path is `pi install npm:bladebro`: the npm package has a `pi` manifest whose
  whole extension is
  [`pi-extension.ts`](https://github.com/dondai44423/bladebro/blob/main/npm/bladebro/pi-extension.ts),
  which resolves the platform binary and calls
  `pi.registerMcpServer("bladebro", { command, args: ["mcp"], exposure: "direct", timeout: 180 })`
  ([setup.md](https://github.com/dondai44423/bladebro/blob/main/docs/setup.md)).
  That pulls an npm-selected native binary outside nix; with the binary from nix, register it
  directly instead.
- pi accepts the same entry in `~/.pi/agent/mcp.json` / `.pi/mcp.json` (`command`, `args`,
  `env`, `cwd`, `exposure`, `description`, `timeout`) or from an extension
  ([pi docs mcp.md](https://pi.dev/docs/mcp), locally at
  `pi-1.6.0/libexec/pi/docs/mcp.md`). Your `lib/claude-mcp.ts` already registers every entry of
  `claude/mcp-browser.json` behind `BROWSER_MCP=1` and yields to a host that ships the same
  server name, so a `bladebro` entry there is the smallest change:

```json
"bladebro": {
  "command": "/home/seroperson/.nix-profile/bin/bladebro",
  "args": ["mcp"],
  "exposure": "direct",
  "timeout": 180,
  "description": "Stealthy agentic browser driver: act, see, state, run, vision"
}
```

- `exposure: "direct"` is what upstream chooses: five small tools, declared to the model.
  pi waits for `direct` servers before the first prompt (up to 10 s)
  ([mcp.md](https://pi.dev/docs/mcp)). With `codemode` exposure the tools cost no schema
  tokens, which matches the reason `lib/claude-mcp.ts` gates browser servers per launch.
- pi stops a stdio server by closing stdin, then SIGTERM, then SIGKILL to its process group.

### Login reuse with bladebro

Bladebro's own model of "logged in" is cookies, and it is explicit about not trusting the
file: `logins.rs` snapshots the live cookie store over CDP (`Storage.getCookies`) into a
sidecar and re-injects it at launch (`Network.setCookies`), because the on-disk SQLite can be
torn or unflushed ([`src/logins.rs`](https://github.com/dondai44423/bladebro/blob/main/src/logins.rs)).
Named sessions (`state save` / `state load`) and per-cookie `state cookies` / `set-cookie` /
`del-cookie` round out the surface ([tools.md](https://github.com/dondai44423/bladebro/blob/main/docs/tools.md)).

For your real Chrome, the real-browser modes behave as follows ([browser-modes.md](https://github.com/dondai44423/bladebro/blob/main/docs/browser-modes.md)):

| Mode | What it does | Works for this machine? |
|---|---|---|
| `clone` | Imports the profile into a bladebro-owned copy and refreshes it whenever the real browser writes newer logins, cookies or storage; the source can stay open | Only with bladebro running on Windows. `copy.rs` copies `Cookies`, `Cookies-journal`, `Local State` verbatim (it lists them as `CRITICAL_AUTH_FILES`), so the copy is decrypted by the launching Chrome, not by bladebro. A Linux bladebro launching Linux Chromium on a copy of the Windows profile cannot read those cookies. |
| `profile` | Launches the live profile; browser must be closed; "Branded Chrome 136+ refuses remote debugging on its default data directory" | Windows only, and it locks you out of Chrome while it runs |
| `attach` | Connects to an existing debug endpoint, reading `DevToolsActivePort` from the selected profile root and dialing `127.0.0.1:<port>`; supports `chrome://inspect#remote-debugging` (Chrome 144+) | Windows only: the port is on the Windows loopback, which NAT mode hides from WSL (`rb.rs` builds the address from the port alone; there is no remote `host:port` form) |
| `auto` | attach if a live endpoint exists, else clone | as above |

So the clean fit is **bladebro.exe on Windows**, spawned by pi in WSL over interop
(`/mnt/c/.../bladebro.exe mcp`), with `rb use` selecting Chrome, `rb profile Default` and
`rb mode clone` (or `attach` through `chrome://inspect#remote-debugging`). The agent's
browser is then a real Chrome on your desktop: you can watch it, and `rb pause` hands input
back to you. The interoperability of stdio was verified above; what was not verified is
bladebro exiting on stdin close under interop and its daemon's lifetime (`BLADE_IDLE_TIMEOUT`,
default 600 s, bounds it).

The WSL-side alternative is the cookie bridge in the next section: bladebro in WSL on its
agent lane, with cookies pushed in through `state set-cookie`.

## Camoufox

Sources: [daijro/camoufox](https://github.com/daijro/camoufox),
[python/README.md](https://github.com/daijro/camoufox/blob/main/python/README.md),
[camoufox.com/python](https://camoufox.com/python/),
[camoufox.com/stealth](https://camoufox.com/stealth/),
[PyPI camoufox](https://pypi.org/project/camoufox/),
[maximoffua/camoufox-nix](https://github.com/maximoffua/camoufox-nix).

### What it is

- A Firefox build for scraping and agents that spoofs the device identity at the C++ level,
  driven through Playwright. The Python package `camoufox` (MIT, 0.5.9) wraps Playwright's
  API, draws a fingerprint per launch from fpgen and hands it to the browser
  ([python/README.md](https://github.com/daijro/camoufox/blob/main/python/README.md)).
- Requirements: Python 3.11+, Playwright below 1.63. `camoufox fetch` installs the paired
  browser build and the fpgen model, pinned by sha256; without it the first launch downloads
  both. Data lives in `~/.cache/camoufox` on Linux
  ([python/README.md](https://github.com/daijro/camoufox/blob/main/python/README.md)).
- Upstream says it is "currently under active development" after a maintenance gap and
  that performance had slipped in the meantime
  ([stealth overview](https://camoufox.com/stealth/)). Treat it as moving.
- Headless modes that matter here: `headless=True` (Firefox headless, patched tells) and
  `headless="virtual"`: a headed browser on a private Xvfb display, Linux only, needs `Xvfb`
  and `setpriv` (util-linux); canvas and WebGL render in software
  ([python/README.md](https://github.com/daijro/camoufox/blob/main/python/README.md)).
- Persistent profiles: `Camoufox(persistent_context=True, user_data_dir=...)` yields a
  `BrowserContext`. `launch_server(...)` / `camoufox server` expose a Playwright websocket
  endpoint usable from any language; a persistent context cannot be served that way.

### Nix install

Not in nixpkgs, and the upstream flow downloads a browser at run time, which nix cannot
accept. [maximoffua/camoufox-nix](https://github.com/maximoffua/camoufox-nix) is the flake
that solves both (created 2026-05-04, CI on every push, Cachix cache `mtech`). Relevant
packages, with the versions it declares:

| Package | Version | Notes |
|---|---|---|
| `camoufox-bin` | 158.0.1-beta.41 | Unpacks the official release and patches it with `autoPatchelfHook` plus a GTK wrapper; Linux x86_64 and aarch64; no Firefox compile. Fonts wired through `FONTCONFIG_FILE` so a bare launch fingerprints like the launchers |
| `camoufox` | 158.0.1-beta.41 | Same browser built from source (compiles Firefox) |
| `python-camoufox` | 0.5.9 | PyPI `camoufox` with a patch making `CAMOUFOX_EXECUTABLE_PATH` authoritative, fpgen model pinned offline, Playwright pair 1.62; "does not download browser or fingerprint data at launch" |
| `camoufox-bin.python-camoufox` | | `python-camoufox` pre-wired to the prebuilt browser; the whole closure never builds Firefox |
| `camofox-mcp` | 1.16.0 | Third-party Node MCP server over `camoufox-js`; also ships `camofox-mcp-http` |
| `camoufox-browser-cli` | 0.1.1 | Third-party Python CLI (PyPI `camoufox_browser`) with optional MCP support, built with MCP enabled |
| `camoufox-reverse-mcp` | 1.8.0 | Python MCP server aimed at JavaScript reverse engineering |
| `foxbridge` | 0.1.1 | CDP-to-Firefox protocol proxy, so CDP clients can drive Camoufox |

Its overlay also adds `pkgs.python3Packages.camoufox`. The README notes `camoufox-mcp-server`
is an intentional placeholder that exits 1; use `camofox-mcp` instead.

For this flake the direct route is an input, taking packages as they are rather than
overlaying them onto `release-26.05` (the launcher comment says it expects nixpkgs-unstable's
Playwright; your pin has 1.59, which satisfies the `<1.63` cap, but the pre-wired pair has
only been tested by them):

```nix
# flake.nix inputs
camoufox-nix = {
  url = "github:maximoffua/camoufox-nix";
  inputs.nixpkgs.follows = "nixpkgs-unstable";
};
# extraSpecialArgs
camoufox = camoufox-nix.packages.${system}.camoufox-bin;
camoufoxPython = camoufox-nix.packages.${system}.camoufox-bin.python-camoufox;
```

Then `onLinux [ camoufoxPython ]` in `home.packages`, with `xvfb` present for
`headless="virtual"`. Their README also shows the overlay form
(`overlays = [ camoufox-nix.overlays.default ]`) if you want `python3Packages.camoufox`
inside a `python3.withPackages`.

To verify before relying on it: `nix build github:maximoffua/camoufox-nix#camoufox-bin.python-camoufox`
substitutes from Cachix only if that cache is trusted for you (your `nixConfig` already adds
`cache.numtide.com`; `mtech.cachix.org` is declared in their flake and nix asks before
using a flake's `nixConfig`). A first build without the cache compiles nothing for
`camoufox-bin`, it only downloads the release zip (hash-pinned in
`packages/camoufox-bin/versions.json`). The recipe is about 100 lines
([`package.nix`](https://github.com/maximoffua/camoufox-nix/blob/main/packages/camoufox-bin/package.nix)),
so vendoring it into `nix/` instead of the input is a real option.

### pi integration

Camoufox ships no MCP server; its integration points are the Python API and the Playwright
websocket from `launch_server`. Options, in order of how well they fit this repo:

1. **A small MCP server of our own** (Python, `mcp` SDK + `camoufox`): launch with
   `headless="virtual"` and a persistent profile, expose a handful of tools (navigate, read,
   act, cookies, screenshot) and register it from `lib/claude-mcp.ts` with a nix-built
   `command`. Full control over the fingerprint options and the cookie import; the pi
   `registerMcpServer` contract is the same as for bladebro.
2. **`camofox-mcp`** from camoufox-nix: ready-made Node MCP server, already wrapped with
   the browser env vars. Third-party (not daijro); audit its tool surface before giving it
   `direct` exposure.
3. **`@playwright/mcp` with `--browser firefox --executable-path <camoufox>`**: upstream's
   generic MCP, but launching the binary bare sends no fingerprint config, so it would be
   Firefox with Camoufox's patches but none of the generated identity; not recommended.
4. **`camoufox-reverse-mcp`** only if the task is JS reverse engineering.

### Login reuse with camoufox

- Firefox stores cookies in `cookies.sqlite` unencrypted on Linux, so a persistent
  `user_data_dir` keeps logins across launches once a login happened in that profile.
- Getting the first login: a display is needed for anything with an MFA prompt. WSLg is off
  on this box; the choices are enabling it (`guiApplications=true` in `.wslconfig`, then a
  headed Camoufox on your desktop), or `headless="virtual"` plus x11vnc/noVNC onto the
  private Xvfb for the one session where you type a code. Both are one-time per profile.
- Cookies from the Chrome bridge below inject cleanly: Playwright's `context.add_cookies()`
  takes name, value, domain, path, secure, httpOnly, sameSite and expiry, which is what CDP
  returns, and works on a persistent context. Map CDP's `sameSite` values
  (`Strict`/`Lax`/`None`, or unset) to Playwright's.
- Caveat, from how the product works rather than one document: Camoufox presents a drawn
  identity (OS, user agent, screen), while the exported cookies were issued to Chrome on
  Windows. Sites that bind a session to the user agent or re-check device signals may ask
  again. Chromium-to-Chromium (Chrome 158 into bladebro's Chromium 158) is the safer pair.

## Reusing Chrome's credentials: what works and what does not

### Why not read the cookie database

- Windows Chrome protects cookies with App-Bound Encryption
  ([Google security blog, 2024](https://security.googleblog.com/2024/improving-security-of-chrome-cookies-on.html),
  cited by Chromium below): the key in `Local State` is wrapped for the Chrome executable by
  an elevated service. A process that is not Chrome on that Windows user cannot unwrap it,
  and a Linux Chromium reading a copy of the file cannot either.
- Chromium's March 2025 post says attackers who lost the file-based route moved to the
  remote debugging port, and that from Chrome 136 `--remote-debugging-port` and
  `--remote-debugging-pipe` "will no longer be respected if attempting to debug the default
  Chrome data directory"; they must be paired with a non-default `--user-data-dir`
  ([developer.chrome.com/blog/remote-debugging-port](https://developer.chrome.com/blog/remote-debugging-port)).
  Your Windows Chrome is 158, so this applies.
- What the browser itself offers instead: Chrome 144 added `chrome://inspect#remote-debugging`,
  where the user enables remote debugging and approves each connection with a dialog; while
  active, Chrome shows the "controlled by automated test software" banner
  ([developer.chrome.com/blog/chrome-devtools-mcp-debug-your-browser-session](https://developer.chrome.com/blog/chrome-devtools-mcp-debug-your-browser-session)).
  Over that session, CDP `Storage.getCookies` returns decrypted values browser-wide; this is
  the mechanism bladebro's `logins.rs` is built on.

### Bridge designs

**A. Windows bladebro.exe as the MCP server (no bridge needed).** Covered under bladebro
above. Install the standalone `.exe` from the release (no Node on Windows is needed for it),
`bladebro rb use` + `rb profile Default` + `rb mode clone` (or `attach` through
`chrome://inspect#remote-debugging`), register `/mnt/c/.../bladebro.exe mcp` in
`claude/mcp-browser.json`. Logins come from the clone, which refreshes from the real profile.
`vision` PNGs land on the Windows side under paths reachable through `/mnt/c`.

**B. Cookie bridge into WSL.** A script run from WSL through interop does the export on
Windows, writes JSON to the WSL filesystem, and the agent browsers import it:

1. Export on Windows, one of:
   - `bladebro.exe` on Windows in `attach` mode, then `bladebro state cookies --json` (the
     CLI exists; the exact JSON shape is to be confirmed on install), or
   - a PowerShell CDP client (`.NET` `ClientWebSocket` is in PowerShell 5.1; about 60 lines):
     read `DevToolsActivePort` from `User Data`, open `ws://127.0.0.1:<port>/devtools/browser/<path>`,
     send `Storage.getCookies`, write the result. Needs the `chrome://inspect` toggle and one
     "Allow" click per connection, or a Chrome started by the script with a copied profile
     and `--user-data-dir=<copy> --remote-debugging-port=<n>`, which needs no click. A copy
     of the whole `User Data` directory carries its own `Local State` key, which the same
     `chrome.exe` under the same Windows user can use; this is the same assumption
     bladebro's clone mode makes, and is listed under "to verify" below.
2. Inject in WSL: `bladebro state set-cookie` per cookie (loop the JSON; the agent lane's
   own `logins.json` then keeps them), or `context.add_cookies()` for Camoufox.

**C. Mirrored networking, then attach from WSL.** `.wslconfig` already carries
`networkingMode=mirrored` commented out. With it, WSL reaches the Windows loopback, so a
Linux bladebro in `attach` mode could connect to a Windows Chrome that has
`chrome://inspect#remote-debugging` enabled, reading `DevToolsActivePort` from
`/mnt/c/Users/pc/AppData/Local/Google/Chrome/User Data/`. It changes networking for the whole
distro and was not tested here; it is the only route where the agent drives your actual
running Chrome from inside WSL.

What does not work: `bladebro` in WSL importing the Windows profile (`clone` or `profile`
modes) for the decryption reason above; a remote `host:port` attach, which bladebro does not
offer; and any plan that decrypts the database off-Windows.

## Suggested rollout

1. bladebro in WSL first: `mkBinary` entry, a PATH wrapper with `xvfb` and `xfwm4`, a
   `bladebro` entry in `claude/mcp-browser.json`. Zero Windows changes; agent lane with a
   persistent profile; `BROWSER_MCP=1 pi` gets the five tools.
2. Cookie export script on the Windows side plus a small `bladebro state set-cookie`
   importer, so the agent lane is logged in where you need it.
3. If you want the agent in your real Chrome: `bladebro.exe` on Windows as a second MCP
   entry (say `bladebro-real`) with `rb mode clone`.
4. camoufox-nix as a flake input, `camoufox-bin.python-camoufox` in `onLinux`, then a thin
   Python MCP server over `Camoufox(headless="virtual", persistent_context=True, user_data_dir=...)`
   registered the same way, with `add_cookies` fed by the same export.

## To verify on this machine

- `camoufox-bin` fetching and launching from Nix on this WSL (release zip hash, GTK and
  `FONTCONFIG_FILE` wiring, software WebGL under `headless="virtual"`).
- Cachix `mtech` substitution with your nix configuration.
- bladebro.exe over interop: exit on stdin close, daemon idle timeout, and whether pi's
  process-group kill reaches the Windows process.
- `bladebro state cookies --json` output shape (for the importer).
- That a copied `User Data` directory decrypts under the same `chrome.exe` and Windows user
  (the assumption behind clone mode and bridge B's click-free variant).
- Whether the sites you care about accept Chrome-issued cookies in a Firefox-identity
  browser (Camoufox) or only in Chromium.

## Sources

- Bladebro: [README](https://github.com/dondai44423/bladebro), [setup.md](https://github.com/dondai44423/bladebro/blob/main/docs/setup.md), [browser-modes.md](https://github.com/dondai44423/bladebro/blob/main/docs/browser-modes.md), [configuration.md](https://github.com/dondai44423/bladebro/blob/main/docs/configuration.md), [tools.md](https://github.com/dondai44423/bladebro/blob/main/docs/tools.md), [CHANGELOG](https://github.com/dondai44423/bladebro/blob/main/CHANGELOG.md), [SUPPORT-MATRIX](https://github.com/dondai44423/bladebro/blob/main/SUPPORT-MATRIX.md), [npm package](https://www.npmjs.com/package/bladebro), [pi.dev package page](https://pi.dev/packages/bladebro), [releases](https://github.com/dondai44423/bladebro/releases), source files `src/logins.rs`, `src/session_profile/copy.rs`, `src/browser/display.rs`, `src/browser/launch.rs`, `src/cli/rb.rs`, `npm/bladebro/pi-extension.ts`, `npm/bladebro/package.json`, `Cargo.toml`
- Camoufox: [daijro/camoufox](https://github.com/daijro/camoufox), [python/README.md](https://github.com/daijro/camoufox/blob/main/python/README.md), [camoufox.com](https://camoufox.com/), [Python interface](https://camoufox.com/python/), [Stealth overview](https://camoufox.com/stealth/), [PyPI](https://pypi.org/project/camoufox/0.5.9b6/)
- camoufox-nix: [maximoffua/camoufox-nix](https://github.com/maximoffua/camoufox-nix), [`packages/camoufox-bin/package.nix`](https://github.com/maximoffua/camoufox-nix/blob/main/packages/camoufox-bin/package.nix), [`packages/python-camoufox/default.nix`](https://github.com/maximoffua/camoufox-nix/blob/main/packages/python-camoufox/default.nix), [`packages/camofox-mcp/package.nix`](https://github.com/maximoffua/camoufox-nix/blob/main/packages/camofox-mcp/package.nix), [NixOS discourse thread on using it](https://discourse.nixos.org/t/getting-calibre-working-with-camoufox-and-browserforge/80925)
- Chrome: [Changes to remote debugging switches to improve security (Chrome 136)](https://developer.chrome.com/blog/remote-debugging-port), [Debug your browser session: Chrome DevTools MCP auto-connect (Chrome 144)](https://developer.chrome.com/blog/chrome-devtools-mcp-debug-your-browser-session), [Chrome DevTools MCP configuration](https://developer.chrome.com/docs/devtools/agents/get-started/configuration), [Chrome Enterprise release notes: custom data directory required for remote debugging](https://support.google.com/chrome/a/answer/7679408), [App-Bound Encryption announcement](https://security.googleblog.com/2024/improving-security-of-chrome-cookies-on.html)
- pi: `mcp.md` and `extensions.md` in `/nix/store/pl6rglmlibsf9dsfzaj4r50418ljimy8-pi-1.6.0/libexec/pi/docs/`, this repo's `pi/extensions/lib/claude-mcp.ts`, `pi/pi`, `claude/mcp-browser.json`, `claude-enable-chrome-wsl.sh`
