# Extraction pipeline

The LootHole extraction playbook lives in the pekingese-showdown repo (the owner, 2026-11-09: "it's
incorrect that we're saving loothole-related .md instructions (like extraction pipelines and etc) to some
out-of-repo files. They must be in our repo or in hunt-re"): the project skill
`.agents/skills/loothole-extraction/SKILL.md` (also reachable as `.claude/skills/loothole-extraction/`).
Read the playbook and the hunt-re protocol in the matching active release worktrees
listed by `git worktree list`. The extraction protocol owns the per-engine toolkit rules

## Release on the first passing rebuild

- Owner, 2026-11-20: "release a site once its first full rebuild passes, and run the second, matching rebuild afterwards"
- Stage 6 starts when a job's log prints `reproduce_check: RELEASE-CANDIDATE {...}` (receipt `<run-a>.release-candidate.json`, import tree = run A), not on the two-run PASS; a later FAIL keeps the site and opens a fix
- Run B then re-queues at the back of the heavy queue (`RUN-B-QUEUED pid <n> ticket <t> log <path>`) and the run-A job exits 0; that exit is the cue to brief the import, and the worker's next status names the run-B pid. `--no-defer` keeps both runs in one hold
- Heavy-job folders live under `/home/seroperson/hunt-work/<slug>/` (owner, 2026-11-20); D:'s free space stays the floor because the Linux disk is a file on D:
- Chain code takes free space only through `work_paths.require_disk_space` (the owner's 5 GB plus the step's measured need) and waits on a process only through the toolkit's bounded wait; `heavy_lock.py` stops a holder that shows no CPU and no writes over its stall window (owner, 2026-11-20: "Ensure by gates, instructions and scripts that this never happens again")
- Follow the god skill’s Verifying section for rebuild ownership and timing. Check the combined stage list and reuse the final delivery for applicable gates and comparisons
- Every release brief identifies its accepted fallback and receipt when available. For a first release
  with no fallback, state that explicitly and name the first acceptance gate. Name any optional
  candidate and the exact release checks and pass conditions. Once current content is accepted and the
  optional comparison shows no release regression, record the accepted fallback and close the optional
  branch in the plan. Reopen only for a named release blocker with evidence or an owner request
- No command `check_job_rules.py` refuses is queued through any wrapper, `heavy_lock.py` and scratchpad drivers included
- A proof runs on a fresh copy each attempt, from the first stage the change touches; stage markers left by an earlier attempt must not let it skip the work it proves (VC ticket 210, 2026-11-21: it skipped every stage and failed in 4 seconds on the old copy)
- A round carries a goal worth an hour or more with its acceptance, never the single next step of the last report: on 2026-11-20 Vampire Clans got 15 rounds in two hours and still queued an untried stage (owner, 2026-11-21: "Review our speed. We again spent the whole day with no progress.")
