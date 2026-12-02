# Pi, Zsh and Neovim latency on WSL

Measured with Pi 1.7.0, Zsh 5.9.2 and Neovim 0.12.6. These are local comparisons, not guarantees. Warm-start timings vary with load, terminal replies and which project is open.

## Pi

- `pi --version` took 424–524 ms. It does not start a session. In a PTY, a configured profile reached its first draw in about 1.1 s after warming the caches, versus about 580 ms with extensions disabled. First draw is not the same as a ready session. In a warm instrumented run, extension imports and factories accounted for 478 ms, led by `pi-subagents` (174 ms), `pi-tool-display` (75 ms) and `pi-web-access` (51 ms). Those extensions remain enabled.
- The local Z.ai footer awaited an HTTP request during `session_start`, `model_select` and `turn_end`. Its refresh now runs in the background, with one request in flight and a five-second timeout. It still publishes quota when ready and won't publish a stale result after switching away from Z.ai or closing the session. With a mocked 750 ms quota response, Pi's `interactiveMode.init` median fell from 984 ms to 252 ms across three paired runs. That isolates the network wait; it is not a claim about live quota request latency.
- To isolate future slowdowns, run `PI_TIMING=1 PI_STARTUP_BENCHMARK=1 pi --agent-dir <scratch-profile> --offline --no-session --no-mcp --no-approve` from a PTY without sending a prompt. Compare the same profile with `--no-extensions`, and then an empty profile. Pi resolves configured packages before the extension filter, and `--no-session` does not make the profile read-only. Copy the profile rather than pointing benchmark state at the live one.

Sources: [Pi v1.7.0 startup benchmark](https://github.com/earendil-works/pi/blob/v1.7.0/packages/coding-agent/src/main.ts), [resource loader](https://github.com/earendil-works/pi/blob/v1.7.0/packages/coding-agent/src/core/resource-loader.ts), [awaited event dispatch](https://github.com/earendil-works/pi/blob/v1.7.0/packages/coding-agent/src/core/extensions/runner.ts), [local quota extension](../pi/extensions/zai-usage.ts).

## Zsh

- `zsh -fic exit` took about 3 ms and `zsh -ic exit` about 25 ms. In a PTY inside the repo, the warm first prompt took about 50–60 ms, the first keystroke could wait another 50 ms, and the next keystroke usually took 2–5 ms. One `zprof` run attributed 46 ms after the first prompt to deferred tasks, including widget binding and completion scripts. `zsh-defer` runs work inside the editor when it becomes idle; deferring a command does not make it asynchronous.
- A missing generated completion cache (common after a tool update) could block the editor. In one run, OpenSpec and `jj` took about 1.2 s and 0.7 s, respectively, to generate completion scripts. Cache misses for command completions now run in workers; the shell registers the result when it's ready. Zoxide and Atuin still load their shell initialization normally. Deferred tasks no longer request unnecessary redraws or reset suggestions, and a failed generator leaves the previous cache file intact.
- With one simulated 700 ms OpenSpec cache miss, time to echo a keystroke sent **after** the generator had started fell from 717 ms to 2 ms (medians of three). The same PTY verified that the completion registered afterward. To diagnose other lag, measure first prompt, next prompt after `:`, individual keystrokes and Tab separately. `zprof` profiles shell functions; avoid recording full xtrace on a shell that loads credentials.

Sources: [Zsh startup files](https://zsh.sourceforge.io/Doc/Release/Files.html#Startup_002fShutdown-Files), [ZLE file-descriptor callbacks](https://zsh.sourceforge.io/Doc/Release/Zsh-Line-Editor.html), [zsh-defer v53a26e2](https://github.com/romkatv/zsh-defer/blob/53a26e2/zsh-defer.plugin.zsh), [local completion cache](../zsh/func.zsh).

## Neovim (`vim` in this shell)

- An empty headless launch reached `NVIM STARTED` in about 68 ms in one warm run. Opening a real file loads additional plugins and language support. The more direct editing-stall repro was an auto-save invoking AstroLSP's synchronous formatter. AstroLSP allowed up to five seconds for a formatter, and auto-save could invoke it after leaving insert mode or switching focus. Auto-save still writes and runs other save hooks, but skips format-on-save by default; explicit `:write` and the manual format mapping still format. With a simulated slow formatter, focus-loss auto-save dropped from 544 ms to 126 ms, and calls to the formatter dropped from one to zero. A subsequent explicit write called the formatter once.
- Mason now waits one second before checking tools and debounces its automatic check for 24 hours rather than refreshing the registry in each new editor. Use `:MasonInstall <tool>` to install a specific tool immediately. `nixd` now uses a Git flake reference for the dotfiles input instead of copying the entire checkout as a path flake.
- Normal `README.md`, Lua and Nix file opens did not reproduce a fatal startup error. These changes reduce two sources of save or startup interruption without hiding real diagnostics. If an error persists, capture its text and filetype from `:messages` or `:LspLog` before changing notification settings.

Sources: [Neovim startup timing](https://neovim.io/doc/user/starting.html#--startuptime), [LSP formatting](https://neovim.io/doc/user/lsp.html#vim.lsp.buf.format()), [auto-save events](https://github.com/okuuva/auto-save.nvim#user-events), [Mason Tool Installer configuration](https://github.com/WhoIsSethDaniel/mason-tool-installer.nvim#configuration), [Nix flake references](https://nix.dev/manual/nix/latest/command-ref/new-cli/nix3-flake.html#flake-references).

### WSL clipboard

Neovim forced OSC 52 for reads as well as writes. A terminal that never answers the read query can stall Neovim for up to 10 seconds. For local WSL Neovim now prefers `win32yank.exe` on `PATH` and falls back to a bounded PowerShell read. Ordinary yanks and puts still use `unnamedplus`. Measured through Neovim: 38–40 ms using `win32yank`, 192–202 ms using the PowerShell fallback. The installed helper is from the [win32yank v0.1.1 x64 release](https://github.com/equalsraf/win32yank/releases/tag/v0.1.1); archive hash: `sha256-JHyaBblDh6iEtJ09sT+AaxZ338OAIPlV9xm+aQImDNY=`.

Source: [Neovim clipboard providers and OSC 52](https://neovim.io/doc/user/provider.html#clipboard).
