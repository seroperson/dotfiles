# Projects

The user's main projects. Each repo's own CLAUDE.md is the full rulebook and every worker loads it
automatically; these cards are what the god needs to route, brief and verify. For any other repo, read its
CLAUDE.md / AGENTS.md / README first, then offer the user a card for this file.

## pekingese-showdown
- **Path:** `~/Development/pekingese/pekingese-showdown` - GitLab `project-pekingese/pekingese-showdown`,
  default branch `main`
- **What:** Hunt: Showdown 1896 player-stats tracker ("the Ledger") plus a static wiki ("the Bayou Index").
  A Prefect worker polls Hunt's CryCloud backend for Steam-authenticated players
- **Stack:** Bun/TypeScript (SvelteKit `webapp/`, `data-service/` gRPC gateway and sole Postgres client,
  `billing-service/`), Python/Prefect (`worker/`, scout worker, extractors), .NET 8 (`hunt-service/`,
  `steam-web-service/`), TimescaleDB via Drizzle, Redis, k8s/Flux, Nix flake for every command
- **Key paths:** `proto/` (gRPC contracts), `data-service/drizzle/schema.ts` (schema + migrations),
  `openspec/` (spec-driven changes), `wiki/`, `kustomize/`, `architecture/`, `INFRA.md` (ops reference)
- **Commands:** test `just platform-test` - e2e `nix run .#test-e2e` - lint `just platform-lint` -
  format `just platform-fmt` - typecheck `bun run check` (webapp) - dev `just ledger-dev`
  (`--with-<svc>` / `--with-all`) - image `nix build .#<svc>-docker`
- **Worktrees:** create with `just platform-worktree <name>` from the primary checkout: makes
  `.claude/worktrees/<name>` on branch `<name>` with its own `.env`, port block and compose project, so
  stacks run side by side. Then `herd spawn ... --worktree .claude/worktrees/<name>`. Never create
  showdown worktrees any other way. `/worktree-close` ships (commit, land on `main`, push, watch the
  deploy): only on the user's ask, run the way SKILL.md's Integration and cleanup says
- **Landing** (only when the user asks): the worker rebases its branch onto `main`, then
  `git -C <primary> merge --ff-only <branch>`. Linear history, never a merge commit
- **Done means:** CI gates on `main` are lint, prose lint, tests and architecture check. Gates run right
  before commit, not mid-task. Behavior changes update the matching `openspec/` spec; features with a docs
  article under `webapp/src/lib/docs/pages/` update it in both locales
- **Rules:** commands live only in `flake.nix` devScripts. Read `INFRA.md` before any prod, cluster, CI,
  deploy, secrets or database work. Tests must be able to fail and assert values. i18n keys mirror
  `en.json` across `ru` / `zh`. No Svelte component-render tests
- **Danger:** never `kubectl rollout restart` a Flux-managed deploy. Never print secrets (`sops -d`,
  `kubectl get secret -o yaml`). Destructive prod data commands (`ledger-restore-player`,
  `ledger-admin-drop`, `ledger-admin-purge-dropped`) are the user's to run - workers only dry-run and hand
  over the command. Fluxcdbot also pushes to `main`: rebase, never force-push. Node 1 CPU/memory is shared
  with pekingese-saver
- **Split safely:** per service (webapp routes, worker flows, single .NET services) once proto and schema
  are settled. Serialize work on `drizzle/schema.ts` + migrations, `proto/`, the three locale JSONs,
  `bun.lock` / `bun.nix`, `architecture/model/`
- **Project skills:** `commit`, `commit-and-verify`, `deslop`, `locale`, `docs-edit`, `ui-design`,
  `architecture-flow-review`, `check-production`, `merge-into-release`, `seo-*` - name them in briefs

## pekingese-cluster
- **Path:** `~/Development/pekingese/pekingese-cluster` - GitLab `project-pekingese/pekingese-cluster`,
  default branch `master`, no CI
- **What:** Flux GitOps repo for the production k3s cluster: shared node 1 (showdown, saver, reminder,
  Plausible) and a Scout-only node 2. **Every commit to `master` is a live production change within 1-2
  minutes**
- **Stack:** Kubernetes manifests, Kustomize, HelmRelease, Flux v2.6, sops + PGP secrets, Python tests via
  Nix
- **Key paths:** `clusters/production/<component>/`, `clusters/production/all-kustomizations.yaml`,
  `clusters/production/sources/`, per-workload `pekingese-*-kustomization.yaml`, `secrets/**` (encrypted),
  `docs/host-hardening.md`, `tests/{monitoring,scout}/`
- **Commands:** `tests/monitoring/run.sh`, `tests/scout/run.sh` (offline). Live state needs
  `ssh root@<node>` then `kubectl` with `KUBECONFIG=/etc/rancher/k3s/k3s.yaml`, or local kubectl through
  `~/.kube/kubevpn.yaml` (details in showdown's `INFRA.md`) - both are production access
- **Worktrees:** same name and branch as the matching showdown worktree, never the in-place `master`
  checkout. The worker's name differs, so create it first:
  `git -C <cluster> worktree add .claude/worktrees/<showdown-name> -b <showdown-name>`, then
  `herd spawn <worker> --profile opus --cwd <cluster> --worktree .claude/worktrees/<showdown-name> --env KUBECONFIG=/dev/null`
- **Workers may, unasked:** read the repo, run the offline tests. **Only with the user's explicit ask:**
  any live read (ssh to a node, kubectl through kubevpn - a worker never adds `--kubeconfig` on its own),
  commit or push to `master`, `kubectl apply` / `annotate`, sops encrypt or decrypt
- **Landing** (only when the user asks): rebase onto `master`, `merge --ff-only`; every landed commit is
  live within minutes once the user pushes
- **Danger:** never print or decrypt a secret value, never put one on a command line. `postgres/`,
  `traefik/`, `monitoring/` changes hit every product at once. Never `kubectl rollout restart` a
  Flux-managed workload. Check node allocation before raising resource requests; land reductions first
- **Split safely:** one worker per component dir or workload kustomization. Serialize
  `all-kustomizations.yaml`, `sources/*`, and any single secrets file (sops re-encrypts it whole)

## hunt-re
- **Path:** `~/hunt-re` - no remote, default branch `main`, no worktree convention
- **Workers start in `~/hunt-re`, always:** `herd spawn <name> --profile <p> --cwd ~/hunt-re`, never
  `--worktree`, so the repo's CLAUDE.md, `.mcp.json` (Ghidra, RTS), hooks and settings load from the
  real checkout. A task the owner wants in a worktree gets one from
  `git -C ~/hunt-re worktree add .claude/worktrees/<name> -b <name>`; the brief names its absolute path
  for every write, script run and git command (`git -C <worktree>`), never the main checkout
- **What:** multi-game reverse-engineering workspace, one dir per target (`hunt/`, `helldivers2/`,
  `darktide/`, `deep-rock-galactic/`, `drg-rogue-core/`, `arc-riders/`, `killing-floor-3/`,
  `mistfall-hunter/`, `space-marine2/`), each with `REPORT.md` / `LEARNING_BOOK.md`. Feeds showdown's Hunt
  tooling (`hunt/proto/`, `hunt/carve_fdp.py`)
- **Stack:** Python `.venv` (unicorn, capstone, lief, Qiling, Triton, miasm, pefile), .NET 8, Ghidra on the
  Windows host through an MCP bridge, the RTS knowledge store (`re-tracking-system/`, MCP-only), Nix
- **Commands:** `just ghidra-mcp-status`, `just ghidra-mcp-ping`, `just ghidra-mcp-call <tool> [json]`,
  `just rt-serve`, `just rt-check`, `just book`
- **Rules:** the SRI invariant outranks everything: everything is reversible statically; never claim static
  impossibility without `SRI-PROOF:` + `SRI-NEXT:`. **Never run or instrument a game or target binary** (no
  launch, debugger, Frida, attach, live MITM) - static RE and emulation only. Check RTS (`rts_search`,
  `rts_radar`) before any new probe; log findings through `rts_*` tools, never markdown. Outputs go to
  `<target>/scratchpad/artifacts/`, never `/tmp`. Commands are capped at 600s - chunk longer work
- **Commits:** pre-authorized in this repo (overrides the global rule); `git push` stays forbidden
- **LootHole extraction:** games for LootHole run the protocol in `~/hunt-re/extraction-protocol/`
  (`README.md` first); your playbook for it is `extraction-pipeline.md` in this skill's directory
- **Done means:** finding logged in RTS with evidence, session closed with `rts_end_session` and an honest
  outcome, Ghidra renames saved (`save_program`)
- **Danger:** never commit binaries or dumps (`.exe`, `.dll`, `.pdb`, `.i64`); never trigger a Ghidra
  language-version upgrade from a script; `helldivers2/daemon/.env` credentials never enter a Nix store
  path
- **Split safely:** one worker per target dir, all in the shared checkout: herd allows one writer per
  tree, so the second writer's `herd send` takes `--force`, and its brief says to commit explicit paths
  under its target only, never `git add -A`. Only one Ghidra instance exists (one program open per MCP
  session), so at most one Ghidra-heavy worker at a time; RTS is session-scoped and safe to share.
  All three worker kinds load the repo's `.mcp.json` servers (pi through its claude-mcp extension)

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
