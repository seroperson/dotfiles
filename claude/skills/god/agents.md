# Agent availability

Edit enabled/disabled below; changes apply to the next dispatch across all projects
Opus runs only on the user's explicit request (owner, 2026-11-07: "Unblock opus agents. Make them only spawnable by manual request, never automatically.")
Claude is reuse-only (owner, 2026-11-09: "Don't spawn any more sonnet/opus agents, we will re-use existing which you already spawned"): never spawn a new claude worker of either profile; brief, reuse and review with the already-spawned sonnet workers per routing.md
Never route or reuse an opus worker on your own judgement, and never pick opus as a reviewer
omp is off (owner, 2026-11-10: "Remove OMP from routing. Keep only PI."): its work goes to pi

| Kind | Status |
|---|---|
| claude | no new spawns; reuse existing sonnet workers; opus only on the user's explicit request, existing worker only |
| pi | enabled |
| omp | disabled |
| codex | enabled |
