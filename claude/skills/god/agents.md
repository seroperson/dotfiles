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

The owner enabled Codex Sol medium for the four managed pekingese-showdown workers on their current assignments on 2026-11-26

The owner authorized one Codex Astra High worker for the remaining Vampire Clans visual repairs in this session

## Provider schedule

Every pi worker of ours runs the model `~/.local/state/god/provider-watch.py` prints, and new workers spawn on that profile (owner, 2026-11-25: "Let's switch workers to GLM-5.3-Flash"; before that 2026-11-25 "Use glm-5.4 as agents", 2026-11-19 "Restart PI agents on Go DeepSeek (if go deepseek doesn't affected by peak)", 2026-11-18 "Are our pi agents run on z.ai? It should, if not.")

- Preference order, the first with quota and not doubled wins: `opencode-go/deepseek-v4.1-flash` (`pids`), `opencode-go/glm-5.3-flash` (`pigl`), `zai/glm-5.4` (`pi`) (owner, 2026-11-26: Go DeepSeek leads off-peak). To reorder, edit `PREFERENCE` in the script

- Peak hours cost double and lose to any provider that is off peak with quota (owner, 2026-11-26: "make Go honor DeepSeek/GLM peak hours"): Go's DeepSeek on weekdays 01:00-04:00 and 06:00-10:00 UTC, z.ai's GLM on weekdays 06:00-10:00 UTC. Go's GLM has no peak. With every provider left doubled, the first in order wins

- Out of quota: Go at 100% of its 5-hour, weekly or monthly meter, z.ai at 97% of its 5-hour or weekly meter. Go's figure must come from the live API or nothing moves; a z.ai figure that is not live counts as available, since z.ai stops calls by itself at its limit. With every provider out nothing moves

- `god-provider-watch.timer` runs `provider-watch.py --apply` every 5 minutes. It restarts each pi worker on another profile than the target, except one that is `working`, `delivering`, `starting` or holds a job, and never while a brief is being delivered. It logs to `~/.local/state/god/provider-switches.log`; copy a move you see there into plan.md. A moved worker sits idle until it gets a continue note, and the wake service asks the god for one. Its unit sources `~/.dotfiles/zsh/machine-based.zshenv` and loads `~/.dotfiles/hermes/machine-based.env`, where the quota probe's keys live
- Max context 400k (owner, 2026-11-26: "All models everywhere must be capped to 400k"): in pi every model above 400k, of every provider, compacts at 400k through `compaction.modelOverrides` reserve tokens in `~/.pi/agent/settings.json`, which resolves to `~/.dotfiles/pi/settings.json`; in OpenCode the same models carry `limit.context: 400000` between the `context-cap` marks of `~/.dotfiles/opencode/opencode.jsonc`. The run's `--sync-context` adds entries for models that appear without one and writes only what it can reproduce byte for byte. omp caps `zai/*` and `deepseek/*` at 400k through `compaction.modelThresholds`, codex through `model_context_window`, Claude Code through `CLAUDE_CODE_AUTO_COMPACT_WINDOW`
- The strict guard is `~/.dotfiles/claude/hooks/peak-guard.sh`, called by `pi/extensions/peak-guard.ts` on every input and turn start in pi and omp: it stops a turn on z.ai in the z.ai peak and on DeepSeek in the DeepSeek peak, on its own API and on Go, whatever the schedule says. `bash peak-guard.sh --test` checks its hours (owner, 2026-11-26: "we must have some strict guard on pi (and likely omp)")
- `oczen` workers, OpenCode on Zen's free DeepSeek V4.1 Flash (200k context, usable only through OpenCode), sit outside the schedule, since `workers()` lists pi profiles only (owner, 2026-11-26: "Restart few GLM-5.4 agents on free deepseek opencode"). After a spawn send `herdr pane send-keys <pane> escape`: OpenCode 2.3.2 opens a What's new dialog that hides the composer until dismissed
- To switch, `herd restart <name> --profile <profile>` every pi worker of ours, never the owner's own panes: it stops the agent in its pane and starts it again on that profile with the same session, keeping the task (owner, 2026-11-18: "It must be not manual steps, but we have some weird switching logic as for now. You must restart agents with `--go` flag or something like that."). It finds a worker by `HERD_WORKER`, or by its pane and session when that env is gone. Restart a worker when it is idle or done; a working one needs `--force`, loses its turn, and gets a `--note` telling it to continue. Re-arm its `herd wait` afterwards. New spawns take the profile of the current target
- A worker placed before a boundary stays there until the target changes

| Kind | Status |
|---|---|
| claude | reuse existing Sonnet workers only; Opus is disabled |
| pi | enabled: the kind for every new worker, on the profile the provider schedule names (`pigl`, see the provider schedule); the owner's own pi panes stay theirs |
| omp | disabled |
| codex | Sol or Astra, for authorized Codex work; weekly limit exhausted until 29 Nov 19:32 local (seen 2026-11-25) |
| opencode | disabled (owner, 2026-11-11: "Stop all deepseek agents. Switch to GLM on z.ai") |
