# Projects

The user's main projects. Each repo's own CLAUDE.md is the full rulebook and every worker loads it
automatically. A project's god card (what the god needs to route, brief and verify) lives in that
project's repo (owner, 2026-11-09: "They must be in our repo or in hunt-re"). Read your project's card at
startup and after every compaction, and a sibling's card before briefing work there. For any other repo,
read its CLAUDE.md / AGENTS.md / README first, then offer the user a card for it.

| Project | Card |
|---|---|
| pekingese-showdown, pekingese-cluster | `~/Development/pekingese/pekingese-showdown/.agents/god.md`; until it lands on `main`, read it in `.claude/worktrees/release-silent-raven/` |
| hunt-re | `~/hunt-re/docs/agents/god.md`; until it lands on `main`, read it in `~/hunt-re/.claude/worktrees/release-silent-raven/` |

For these three repos the fleet works in one worktree per repo, the open release worktree (owner,
2026-11-10: "we need to keep our work in a single worktree across all repositories"); the cards say how

## dotfiles
- **Path:** `~/.dotfiles` - GitHub `seroperson/dotfiles`, default branch `master`
- **What:** home-manager flake configuring this machine (and macOS) end to end, including every agent's
  config: claude (settings, hooks, agents, skills - this god lives in `claude/skills/god/`), pi
  extensions, omp, herdr config and plugins, zsh
- **Commands:** apply `just switch-linux` (`home-manager switch --impure --flake .#seroperson`), update
  inputs `just update`, hook self-tests `bash claude/hooks/<hook>.sh --test`, herdr tab restore
  `just herdr-restore`
- **Rules:** new files must be `git add`-ed before a switch (the flake sees tracked files only). Most files
  under `claude/`, `pi/`, `herdr/`, `zsh/` are live symlinks into the main checkout, so edits there apply
  to every running agent at once - writers work in a worktree (`herd spawn --worktree`), where edits stay
  inert until applied. Verify inside the worktree: `bash claude/hooks/<hook>.sh --test`,
  `claude/skills/god/herd --test`. Only new files or structural `home.nix` changes need a switch
- **Danger:** editing `claude/settings.json`, hooks or `herdr/config.toml` changes every live agent session
  at once - one worker at a time, and tell the user. `windows/` scripts need sudo or touch the Windows host.
  `private/` is a gitignored nested repo, never write there. `zsh/machine-based.zsh` holds machine secrets
- **Split safely:** `home.nix`, `flake.nix`, `flake.lock` collide; everything else splits by directory
