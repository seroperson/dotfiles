# Agent availability

Edit enabled/disabled below; changes apply to the next dispatch across all projects
Claude is reuse-only (owner, 2026-11-09: "Don't spawn any more sonnet/opus agents, we will re-use existing which you already spawned"): never spawn a new claude worker of either profile; brief, reuse and review with the already-spawned sonnet workers per routing.md
omp is off (owner, 2026-11-10: "Remove OMP from routing. Keep only PI."): its work goes to pi
Every new worker is a pi agent on the model the provider schedule below names; non-RE work reuses the existing Sonnet (owner, 2026-11-11: "Stop all deepseek agents. Switch to GLM on z.ai", "Paused work - continue it on opencode-go GLM workers")
For now only two kinds of worker run: pi for reverse engineering and every new worker, and the existing Sonnet workers for non-RE work; codex waits until the owner lifts this (owner, 2026-11-11: "keep only ... sonnet (for non-re work) temporarily")

Task-scoped exception (owner, 2026-11-18: "Use codex sol agents to do implementation."): codex is enabled on the `sol` profile for the LootHole implementation work of this request (3D view loading, and the site work that follows); extraction stays with pi. Extended (owner, 2026-11-18: "While we're waiting, let codex agent to review the existing (or non-existing) login functionality. It must work and we must prepare everything to ship it in our next release."): codex sol also takes the LootHole login (accounts) review and its release preparation, the cluster side included (owner, 2026-11-18: "Codex, like the news")

Task-scoped exception (owner, 2026-11-19: "And start another agents reviewing `We Harvest Shadows` and `Vampire Clans` and `Sword Hero` data and websites. Some are missing data, some are missing models, some are missing icons, etc. Review them and make sure they're prepared for release. You can use codex sol for review and pi go on deepseek for implementation."): codex sol reviewers rev-whs, rev-vc and rev-sh, one per game, and pi on `pids` implementers for their fixes, beyond the session limit for this request

Task-scoped exception (owner, 2026-11-15: "Don't fan out more, all the work does this 1 codex agent"): `impl-cdn-headroom` is the one Codex worker for LootHole CDN image URLs and proxy headroom, including the paired cluster change, gates and deployment; no other worker or review fan-out for that task

Task-scoped exception (owner, 2026-11-19: "Also let some codex agent fix `In a last defense, lead your tribe against the Empire.` - it's only such short in EN, not in other languages. Check this slogan for every game, it must match between languages"): codex sol (`impl-loothole-ui`) takes the slogan parity fix across every LootHole game

Task-scoped exception (owner, 2026-11-20: "`Move the heavy jobs' working folders from D: to the Linux disk` - do it. And clear leftovers. Make codex run it." and "`release a site once its first full rebuild passes, and run the second, matching rebuild afterwards.` - do it. Make codex run it."): codex on `sol-re` runs both in ~/hunt-re, as `impl-work-root` (heavy-job work folders on the Linux disk and the leftover cleanup) and `impl-release-first` (a site releases on its first passing full rebuild, the second rebuild and comparison follow), beyond the session limit for this request

Task-scoped exception (owner, 2026-11-20: "WSL crashed for some reason. Continue all and also check why it happened. Use codex"): codex on `sol` runs the crash investigation as `ops-wsl-crash` in ~/.dotfiles, beyond the session limit for this request

## Provider schedule

The owner (2026-11-19): "Restart PI agents on Go DeepSeek (if go deepseek doesn't affected by peak)". OpenCode Go lists no peak hours or time-of-day pricing for DeepSeek (opencode.ai/docs/go and docs/console/go, checked 2026-11-19), so every pi worker runs `opencode-go/deepseek-v4.1-flash` (`pids`) at all hours. This replaces the 2026-11-18 z.ai schedule ("Are our pi agents run on z.ai? It should, if not.")

- If Go's 5-hour or weekly limit runs out, move to `zai/glm-5.3-flash` (`pi`) outside z.ai peak (06:00-10:00 UTC weekdays), otherwise `opencode-go/glm-5.3-flash` (`pigl`), and log it in plan.md
- `~/.local/state/god/provider-watch.py` now always prints `pids`; no boundary watcher runs
- To switch, `herd restart <name> --profile <profile>` every pi worker of ours, never the owner's own panes: it stops the agent in its pane and starts it again on that profile with the same session, keeping the task (owner, 2026-11-18: "It must be not manual steps, but we have some weird switching logic as for now. You must restart agents with `--go` flag or something like that."). It finds a worker by `HERD_WORKER`, or by its pane and session when that env is gone. Restart a worker when it is idle or done; a working one needs `--force`, loses its turn, and gets a `--note` telling it to continue. Re-arm its `herd wait` afterwards. New spawns take `pids`
- Placements made before the next boundary stand until that boundary

| Kind | Status |
|---|---|
| claude | reuse existing Sonnet workers only; Opus is disabled |
| pi | enabled: the kind for every new worker, on the profile the provider schedule names (`pids`, see the provider schedule); the owner's own pi panes stay theirs |
| omp | disabled |
| codex | Sol or Astra, for authorized Codex work |
| opencode | disabled (owner, 2026-11-11: "Stop all deepseek agents. Switch to GLM on z.ai") |
