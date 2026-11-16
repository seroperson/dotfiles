# Agent availability

Edit enabled/disabled below; changes apply to the next dispatch across all projects
Opus runs only on the user's explicit request (owner, 2026-11-07: "Unblock opus agents. Make them only spawnable by manual request, never automatically.")
Claude is reuse-only (owner, 2026-11-09: "Don't spawn any more sonnet/opus agents, we will re-use existing which you already spawned"): never spawn a new claude worker of either profile; brief, reuse and review with the already-spawned sonnet workers per routing.md
Never route or reuse an opus worker on your own judgement, and never pick opus as a reviewer
omp is off (owner, 2026-11-10: "Remove OMP from routing. Keep only PI."): its work goes to pi
Every new worker is a pi agent on the model the provider schedule below names; non-RE work reuses the existing Sonnet (owner, 2026-11-11: "Stop all deepseek agents. Switch to GLM on z.ai", "Paused work - continue it on opencode-go GLM workers")
For now only two kinds of worker run: pi for reverse engineering and every new worker, and the existing Sonnet workers for non-RE work; codex waits until the owner lifts this (owner, 2026-11-11: "keep only ... sonnet (for non-re work) temporarily")

Task-scoped exception (owner, 2026-11-15: "Don't fan out more, all the work does this 1 codex agent"): `impl-cdn-headroom` is the one Codex worker for LootHole CDN image URLs and proxy headroom, including the paired cluster change, gates and deployment; no other worker or review fan-out for that task

## Provider schedule

The owner (2026-11-11): "when deepseek peak interval appears, switch to glm. When GLM peak appears, switch to deepseek. When z.ai tokens are exausted and we're on glm, switch to glm on opencode-go"

| UTC, Monday to Friday | Owner's time (UTC-3) | Model, routing.md profile |
|---|---|---|
| 01:00-04:00, DeepSeek peak | 22:00-01:00 | `zai/glm-5.3-flash` (`pi`); `opencode-go/glm-5.3-flash` (`pigl`) once z.ai's 5-hour or weekly quota is 97% used |
| 06:00-10:00, both at peak | 03:00-07:00 | `opencode-go/glm-5.3-flash` (`pigl`): the two rules collide, and GLM on OpenCode Go has no peak pricing |
| every other hour, and weekends | | `opencode-go/deepseek-v4.1-flash` (`pids`) |

- Peak hours: DeepSeek 01:00-04:00 and 06:00-10:00 UTC, z.ai 06:00-10:00 UTC, weekdays only (opencode.ai/docs/console/go, docs.z.ai/devpack/overview)
- `~/.local/state/god/provider-watch.py` prints the target now; with `--until-change` it waits and exits with one line when the target changes. Keep it running in the background (Bash `run_in_background`), and start it again after each exit and after a restart or compaction
- On a change, switch every pi worker of ours, never the owner's own panes. `herdr pane run <pane> "/model <provider/model>"` only opens pi's model picker, and its default scope (`enabledModels` in `~/.pi/agent/settings.json`: `zai/*`, `deepseek/*`) hides opencode-go, so the list looks empty. Then press `herdr pane send-keys <pane> tab` until `herdr pane wait-output <pane> --regex '→ +<model>'` matches, and confirm with `herdr pane send-text <pane> $'\r'`: `send-keys enter` does not select. The status bar then names the new model, and the session jsonl's next assistant message names the provider. New spawns take the target's profile. Log the switch in plan.md
- Placements made before the next boundary stand until that boundary

| Kind | Status |
|---|---|
| claude | no new spawns; reuse existing sonnet workers; opus only on the user's explicit request, existing worker only. Exception on that request (owner, 2026-11-11: "Start Opus agent to redesign how we display upgradable objects"): one new opus worker, `upgrade-design`; and (owner, 2026-11-11: "Stop the URL reviewer - it must be started on Opus") one new opus worker, `url-opus`; and (owner, 2026-11-14: "Plan Option B ... Let Opus plan everything") one new opus worker, `media-plan`, which also does the cluster parts, and since 2026-11-14 the 6.3 fixes the owner picked it for; and (owner, 2026-11-14, chose "Sonnet reviewer" for the art-storage release) one new sonnet worker, `art-review` |
| pi | enabled: the kind for every new worker, on the profile the provider schedule names (`pi`, `pigl` or `pids`); the owner's own pi panes stay theirs |
| omp | disabled |
| codex | disabled for now (owner, 2026-11-11: "keep only ... sonnet (for non-re work) temporarily") |
| opencode | disabled (owner, 2026-11-11: "Stop all deepseek agents. Switch to GLM on z.ai") |
