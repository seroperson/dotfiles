# ⚙️ seroperson's dotfiles

<div align="center">
<p>
  <a href="https://github.com/seroperson/dotfiles/pulse">
    <img alt="Last commit" src="https://img.shields.io/github/last-commit/seroperson/dotfiles?style=for-the-badge&logo=speedtest&color=8bd5ca&logoColor=D9E0EE&labelColor=302D41"/>
  </a>
  <a href="https://github.com/seroperson/dotfiles/blob/master/LICENSE">
    <img alt="License" src="https://img.shields.io/github/license/seroperson/dotfiles?style=for-the-badge&color=ee999f&logoColor=D9E0EE&labelColor=302D41" />
  </a>
  <a href="https://github.com/seroperson/dotfiles/stargazers">
    <img alt="Stars" src="https://img.shields.io/github/stars/seroperson/dotfiles?style=for-the-badge&logo=polestar&color=c69ff5&logoColor=D9E0EE&labelColor=302D41" />
  </a>
  <a href="https://seroperson.me/">
    <img alt="" src="https://img.shields.io/badge/seroperson.me-blue?label=website&style=for-the-badge&logo=starship&color=8aadf3&logoColor=D9E0EE&labelColor=302D41" />
  </a>
</p>
</div>

Configuration which I use for my daily development purposes.

WSL: [disk latency and online mitigation](doc/wsl-disk-latency.md), [performance experiments](doc/wsl-performance-experiments.md), [Windows script inventory](windows/inventory/README.md), [backup size](doc/wsl-backup-size.md), and [recovery launchers](doc/wsl-recovery.md)

## ✨ Features

- Installation and building is fully managed by `nix`.
- Powered by [zimfw/zimfw][19] plugin manager (see `zsh/.zimrc` for all used plugins) lightweight `zsh` shell.
- [zimfw/minimal][16] theme.
- [zoxide][18] to jump around most used directories (mapped to `j` command).
- Automatically starts `herdr`.
- Automatically inits `gpg` and `ssh-agent` sessions.
- Optional local HTTP proxy auto-detect (`proxy` flake flag, see `proxy/proxy.zsh`).
- Store sensitive settings under untracked `zsh/machine-based.zsh` file.
- Optional untracked `private/` repo (nix module, zsh, git ignores), read only with `--impure`.
- Comes with many development utils, like [eza][2], [rg][4], [jq][3] (see `home.nix` for complete list).
- Customized [AstroNvim][1] community distribution.

Some overview is also available in my article [⚙️ Managing dotfiles with Nix][20].

## 📲 Preview without installation

<p align="center">
  <img src="doc/docker.gif" alt="Preview using docker" width="700px">
</p>

To try this configuration, you can either start it in Docker container or using `nix develop` shell:

<details>
<summary>Docker</summary>

```sh
nix build github:seroperson/dotfiles#docker
docker load < ./result
docker run --rm -it seroperson.me/dotfiles
```

</details>

<details>
<summary>nix develop</summary>

You'll also need to redefine your `HOME` and `USER` environment variables:

```sh
mkdir -p /tmp/test
USER=seroperson-preview HOME=/tmp/test nix develop --impure github:seroperson/dotfiles
```

</details>

## 🚀 Installation

Initially, only `nix` and `git` must be installed. Be sure that nix is up-to-date:

```sh
nix-channel --add https://nixos.org/channels/nixpkgs-unstable
nix-channel --update
```

Clone the repository:

```sh
git clone https://github.com/seroperson/dotfiles $HOME/.dotfiles/
```

And then let the `home-manager` do the rest:

```sh
home-manager init --switch $HOME/.dotfiles/ --flake $HOME/.dotfiles/
```

or using `nix`, if `home-manager` is unavailable:

```sh
export NIX_CONFIG="extra-experimental-features = nix-command flakes"
nix run github:nix-community/home-manager -- init --switch $HOME/.dotfiles/ --flake $HOME/.dotfiles/
```

> **macOS (Apple Silicon):** the commands above resolve to the Linux
> configuration. On macOS, target the darwin home configuration explicitly:
>
> ```sh
> home-manager switch --flake $HOME/.dotfiles#seroperson@darwin
> ```
>
> or, if `home-manager` is unavailable:
>
> ```sh
> export NIX_CONFIG="extra-experimental-features = nix-command flakes"
> nix run github:nix-community/home-manager -- switch --flake $HOME/.dotfiles#seroperson@darwin
> ```

Next, you should do `chsh $USER -s $HOME/.nix-profile/bin/zsh` and re-login. On
macOS the shell must be listed in `/etc/shells` before `chsh` will accept it:

```sh
echo "$HOME/.nix-profile/bin/zsh" | sudo tee -a /etc/shells
chsh -s "$HOME/.nix-profile/bin/zsh"
```

Finally, be sure to install [Nerd Font][14] and [Catpuccin theme][15] (`mocha` variant) for your terminal.

## 📦 Update packages

In order to update installed packages, use the following commands:

```sh
nix-channel --update
nix-env -u --always
nix flake update
```

And then re-init `home-manager` with command from section above.

Alternatively, to bump just the flake inputs and rebuild in a single step
(run from the repo root):

```sh
nix flake update && home-manager init --switch . --flake .
```

## 🚦 Troubleshooting

Usually nix doesn't work as expected and you don't know what to do.
It is good idea to start your troubleshooting with global cleanup:

```sh
nix-channel --update
nix-env -u --always
rm /nix/var/nix/gcroots/auto/*
rm -rf $HOME/.cache/nix
nix-collect-garbage -d
```

Also it's possible to debug nix variables using `nix repl`. For example, to
load flake into repl, you can do the following:

```sh
nix repl

nix-repl> :lf ./
nix-repl> builtins.attrNames homeConfigurations.seroperson
```

## 🧠 Agent setup

One source per concern, linked or bridged into every harness by `home.nix`:

| Concern | Source | How it reaches the harnesses |
| --- | --- | --- |
| Rules | `claude/AGENTS.md` | linked under each harness's own user-level name (`CLAUDE.md` for Claude Code, `AGENTS.md` for the rest, appended to hermes' `SOUL.md`) |
| Skills | `~/.claude/skills`, a plain directory for hand-written skills | native in Claude Code and OpenCode v2, linked into `~/.codex/skills` and `~/.omp/agent/skills`, listed for `pi`, `zcode` and `hermes` |
| Shell and edit guards | `claude/hooks/*` | run as hooks from `claude/settings.json`, `codex/hooks.json` and `zcode/config.json`, registered for hermes in `nix/hermes.nix`; `pi`, `omp` and OpenCode call the same scripts through `pi/extensions/lib/claude-hooks.ts` |
| MCP servers | Claude Code's own config (`~/.claude.json`, `.mcp.json`) | merged for `pi`, `omp` and OpenCode by `pi/extensions/lib/claude-mcp.ts`; codex keeps its `[mcp_servers]` in `config.toml` |

`just check` runs every test and self-check in the repo that runs on Linux.

### God orchestrator

`claude/skills/god` turns one Claude Code session into an orchestrator that
spawns and steers `claude`, `pi`, `omp` and `codex` workers as ordinary `herdr`
tabs, so any worker can also be driven by hand.

- `claude-god` in a herdr pane inside a project (or `prefix+ctrl+g`) starts it on
  Sonnet; `pi-god`, `omp-god` and `codex-god` start the same orchestrator on those
  agents. `--resume` reopens that project's god, `/god` promotes a running Claude
  Code session
- `routing.md` is the routing policy - profiles, task rules and limits - read
  live on every spawn, `herd routing --check` validates an edit
- `projects.md` and `environment.md` are what the god always knows; add a card
  when a new project becomes a regular
- `herd` is the god's CLI over herdr (`herd status` works from any shell),
  state lives in `~/.local/state/god/<repo>/`; self-check with `herd --test`

## 🩹 Local patches

Some installed tools patch themselves outside of `home-manager`'s control:
`pi` materializes its extension tree (`~/.pi/agent/npm/node_modules`) on its
own, so any fix applied there is wiped by every `pi update` / `pi install`.
Such fixes live in `pi/patches/` as `<package>--<description>.patch` files and
are re-applied automatically:

- on every `home-manager switch` (see `applyPiPatches` in `home.nix`)
- right after `pi update` / `pi install` (the `~/.local/share/bin/pi` wrapper)

To add a patch: drop a `<package>--<description>.patch` into `pi/patches/`
(`git add` it - the flake only sees tracked files). A version bump that shifts
the patched source fails the dry-run and warns on the next switch, so the
patch can be rebased.

## 📂 Nix Guides

`nix` is not easy thing to get started with, but luckily it has a lot of guides available across the web.
Here are some of them:

- [Scrive Nix Workshop][7]
- [Introduction to Flakes][5]
- [Packaging software with Nix][10]
- [Home Manager Configuration Options][9]
- [Home Manager modules/][8]
- [Shebang Scripts in Nix Derivations][6]

[1]: https://astronvim.com/
[2]: https://github.com/eza-community/eza
[3]: https://github.com/jqlang/jq
[4]: https://github.com/BurntSushi/ripgrep
[5]: https://nixos-and-flakes.thiscute.world/nixos-with-flakes/introduction-to-flakes
[6]: https://gist.github.com/CMCDragonkai/e82bce7bea30e28ebe6796025aa9e722
[7]: https://scrive.github.io/nix-workshop/index.html
[8]: https://github.com/nix-community/home-manager/tree/master/modules
[9]: https://nix-community.github.io/home-manager/options.xhtml
[10]: https://docs.replit.com/tutorials/replit/nix-packaging
[13]: https://github.com/marlonrichert/zsh-autocomplete
[14]: https://github.com/ryanoasis/nerd-fonts
[15]: https://github.com/catppuccin
[16]: https://github.com/zimfw/minimal
[18]: https://github.com/ajeetdsouza/zoxide
[19]: https://github.com/zimfw/zimfw
[20]: https://seroperson.me/2024/01/16/managing-dotfiles-with-nix/
