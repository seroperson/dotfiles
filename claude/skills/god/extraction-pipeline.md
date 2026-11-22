# Extraction pipeline

The LootHole extraction playbook lives in the pekingese-showdown repo (the owner, 2026-11-09: "it's
incorrect that we're saving loothole-related .md instructions (like extraction pipelines and etc) to some
out-of-repo files. They must be in our repo or in hunt-re"): the project skill
`.agents/skills/loothole-extraction/SKILL.md` (also reachable as `.claude/skills/loothole-extraction/`).
Until it lands on `main`, read it in the release worktree
`~/Development/pekingese/pekingese-showdown/.claude/worktrees/release-silent-raven/`. The protocol itself
is `~/hunt-re/extraction-protocol/`, worked on in `~/hunt-re/.claude/worktrees/release-silent-raven/` by
every extractor, with one shared toolkit per engine under `extraction-protocol/engines/`

## Release on the first passing rebuild

- Owner, 2026-11-20: "release a site once its first full rebuild passes, and run the second, matching rebuild afterwards"
- Stage 6 starts when a job's log prints `reproduce_check: RELEASE-CANDIDATE {...}` (receipt `<run-a>.release-candidate.json`, import tree = run A), not on the two-run PASS; a later FAIL keeps the site and opens a fix
- Run B then re-queues at the back of the heavy queue (`RUN-B-QUEUED pid <n> ticket <t> log <path>`) and the run-A job exits 0; that exit is the cue to brief the import, and the worker's next status names the run-B pid. `--no-defer` keeps both runs in one hold
- Heavy-job folders live under `/home/seroperson/hunt-work/<slug>/` (owner, 2026-11-20); D:'s free space stays the floor because the Linux disk is a file on D:
- Chain code takes free space only through `work_paths.require_disk_space` (the owner's 5 GB plus the step's measured need) and waits on a process only through the toolkit's bounded wait; `heavy_lock.py` stops a holder that shows no CPU and no writes over its stall window (owner, 2026-11-20: "Ensure by gates, instructions and scripts that this never happens again")
- A full run is queued only after the report shows the chain's step list with every new stage in it: on 2026-11-20 Vampire Clans' run-a4 passed its checks with seven fixture-tested stages that were never wired in, and carried none of them; its next run then died 18 minutes in on a wired stage that had never run on real data, so every new stage runs on a copy of the last full run's tree first
- No command `check_job_rules.py` refuses is queued through any wrapper, `heavy_lock.py` and scratchpad drivers included
- A proof runs on a fresh copy each attempt, from the first stage the change touches; stage markers left by an earlier attempt must not let it skip the work it proves (VC ticket 210, 2026-11-21: it skipped every stage and failed in 4 seconds on the old copy)
- A round carries a goal worth an hour or more with its acceptance, never the single next step of the last report: on 2026-11-20 Vampire Clans got 15 rounds in two hours and still queued an untried stage (owner, 2026-11-21: "Review our speed. We again spent the whole day with no progress.")
