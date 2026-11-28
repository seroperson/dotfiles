# Environment

Stable facts about the machine every worker runs on. Check a version with `--version` when a feature
depends on it.

## Host
- WSL2 on Windows (Arch Linux distro), zsh. Windows drives at `/mnt/c`, `/mnt/d`; clipboard is
  `/mnt/c/Windows/System32/clip.exe`. Windows-side tools (Ghidra for hunt-re) are reached over bridges,
  never launched from WSL by a worker
- The WSL disk is a sparse file on D (`D:\WSL`), so `/` and D share free space, and a deletion on `/`
  shows on D only after `sudo -n fstrim -v /` (passwordless; it returned 8 GB at once on 2026-11-12);
  `wsl-system.sh` installs a thrice-daily fstrim timer only where `arch-retain-blocks.service` is
  absent, and this machine runs `arch-retain-blocks` and `arch-online-reclaim.timer` instead
- The whole user environment is a home-manager flake at `~/.dotfiles` (see the dotfiles project card).
  `~/.local/share/bin` wraps `claude` and `pi` and sits ahead of `~/.nix-profile/bin` in PATH
- Toolchain on PATH: git, jj, just, gh, glab (GitLab remotes), docker, bun, node, python3, java, sbt, rtk
- `~/.kube/kubevpn.yaml` reaches the production cluster whenever the kubevpn tunnel is up, so local
  `kubectl` can be production access (pekingese-cluster card)

## herdr (the multiplexer every agent lives in)
- Inside a herdr pane `HERDR_ENV=1`, `HERDR_PANE_ID`, `HERDR_TAB_ID`, `HERDR_WORKSPACE_ID` are set. The CLI
  talks to the current server; most commands print JSON, errors are JSON on stderr with exit 1
- Prefix `ctrl+t`. The human moves between agents with `ctrl+n` / `ctrl+p`, workspaces with `prefix+n/p`,
  tabs with `prefix+ctrl+n/p`, runs the palette with `prefix+space`, starts a god with `prefix+ctrl+g`
- Agent statuses: `idle`, `working`, `blocked` (approval or question UI on screen), `done` (finished, not
  yet seen by a human), `unknown`. `idle` and `done` both mean ready for input
- Built-in agent kinds for `herdr agent start --kind` include `claude`, `pi`, `omp`, `codex`, `hermes`.
  zcode is not a kind (the human launches it with `prefix+z`)
- Full CLI reference: run `herdr --skill` once if you need a command `herd` does not wrap

## Agents
- **claude** - Claude Code defaults to Sonnet and loads the user’s skills, subagents and MCP servers
- **pi** - default `zai/glm-5.4`. Models: `zai/glm-5.4`, `zai/glm-5.3-flash`, `zai/glm-5.3`, `zai/glm-5.3-highspeed`,
  `zai/glm-5.2`, `deepseek/deepseek-flash`, `deepseek/deepseek-v4-pro`; thinking rides the id
  (`zai/glm-5.3:high`). Pay per token and cheap. Extensions mirror the Claude guards; pi-subagents is
  installed
- **omp** (oh-my-pi) - same zai/deepseek models as pi, default `zai/glm-5.4:high`. Reads the shared
  rules from `~/.omp/agent/AGENTS.md` and the skills from `~/.omp/agent/skills`, and gets MCP servers
  and guards from the same extensions as pi through `~/.omp/agent/extensions`. Has its own task
  subagents and worktree isolation
- Every harness reads one rules file, `claude/AGENTS.md`, under its own user-level name

## Guards every agent hits
Hooks reject these, so never brief a worker to do them and never try to route around them:
- `sleep` in a shell command (wait with `run_in_background` + its notification, `herdr agent wait`,
  `herdr pane wait-output`, or `curl --retry-connrefused --retry 10` for ports)
- `A && B &` chains (put `&` on its own statement or group with `( ... ) &`)
- destructive commands blocked by dcg (`dcg explain` names the rule)
- path-type flakes (`getFlake ./.`, `path:`): use `.`, `git+file://$PWD`, `--inputs-from .`
- comments that restate code, narrate a change, use a long dash or end a one-liner with a period
- browser `screenshot` / `zoom` actions (read pages as text)
- rtk transparently rewrites token-heavy commands (`git`, `ls`, `gh`, `kubectl`); `rtk proxy <cmd>` gives
  raw output. Claude skips the rewrite for git inside `.claude/worktrees/`

## Ground rules
`~/.claude/CLAUDE.md` (no commits or pushes unless asked, read-only towards the outside world) binds you
and every worker. On top: hunt-re pre-authorizes commits (never push), and no agent prints a secret or
puts a real secret value on a command line
