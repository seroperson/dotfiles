# Extraction pipeline - the god's playbook for LootHole game extractions

Read this before any brief that extracts a game for LootHole. The stages, roles and
message files are in `~/hunt-re/extraction-protocol/README.md`; this file is your part:
what to send, what to ask, what to keep. `<state>` below is your state dir, written out
as an absolute path in every message.

## Running it

- Every extractor agent (the `re-<slug>` worker, the tooling worker, any helper) starts in
  `~/hunt-re`: `herd spawn <name> --profile <p> --cwd ~/hunt-re`, never `--worktree`.
  The owner, 2026-11-05: "Edit the extractor agents - they always must start in hunt-re
  directory". When a game's work must live in a worktree, create it with
  `git -C ~/hunt-re worktree add .claude/worktrees/<name> -b <name>`; the session still
  starts in `~/hunt-re`, and the brief gives the worktree's absolute path as the place for
  every write, script run and git command (`git -C <worktree>`), never the main checkout
- Every extractor brief carries a "hunt-re toolkit" section (the owner, 2026-11-06: "ensure
  it uses all the hunt-re toolkit during his research"): read `~/hunt-re/CLAUDE.md` in
  full; RTS from `rts_briefing` and `rts_search`/`rts_radar` through logging to an honest
  `rts_end_session`; the push loop and `verify-direction` before DONE; Ghidra over the
  `ghidra-mcp` server; the `.venv` toolchain and `APPROVED.md`; `TECHNIQUES.md` and
  `re-book/` before a new method. The report names its RTS session and logged ids
- One worker per game, `re-<slug>`, profile from `herd routing` (the reverse-engineering
  row), a tab in `~/hunt-re` as above, `--allow-commit` (hunt-re is pre-authorized). The
  same worker carries the game through stages 1, 4 and 8
- hunt-re is one shared checkout and herd allows one writer per tree: the second and
  later concurrent `re-<slug>` sends take `--force`, and their briefs say to commit
  explicit paths under `<slug>/` only, never `git add -A`. At most one Ghidra-heavy
  worker at a time
- Before the first game, and whenever a game's engine has no adapter, run the tooling
  brief below first
- The loothole agent is the owner's LootHole session, not a herd worker. You message it
  at stages 2, 6 and 8 only: write `<state>/briefs/msg-loothole-<slug>-<stage>.md`, check
  `herd status --all` that nobody is typing in that pane, write the callback text to a
  message file and run `herd relay <exact-session-id> <message-file>`. Require a message-specific
  receipt, then check the report file when the agent finishes. Queued or accepted while busy
  does not mean a new turn started. An unconfirmed
  relay must be checked or recovered without pasting it again
- The owner may start or steer a game from the LootHole session. The loothole agent then
  writes `<state>/reports/loothole-<slug>-request.md`, the owner's words verbatim, and
  messages your session. Act on it within this playbook as the owner's request; the gates
  are still yours to ask
- Gates are yours to ask, with AskUserQuestion, right before the next stage. Quote each
  answer under `## Authorizations (verbatim)` in `plan.md`
- Tools: the owner approved the toolbox list and a rule for new tools on 2026-10-28
  (`~/hunt-re/extraction-protocol/APPROVED.md`). G1 asks only about a tool the dossier
  still marks `needed`
- Verify before relaying: a DONE report without a passing `dossier_check.py` or
  `manifest_check.py` tail goes back to the worker
- A `BLOCKED` report on a plan step: relay it, and if the owner wants a fresh look, send
  a read-only brief to an opus worker to run the `ceiling-push` skill on that step
- Patch check: run `build_id.py <build_root> <appid>` and compare with the current
  `delivery/dossier.json` when the owner mentions a patch, and once a week for every game
  in `live`. A new build id starts stage 8

## Brief templates

Each herd brief keeps the standard shape: Objective, Context, Acceptance, Scope, Out of
scope.

### Tooling (before stage 1), to an implementation worker in `~/hunt-re`

- Objective: the protocol scripts and the engine adapter that the next game needs exist
  and refuse bad input
- Context: `extraction-protocol/TOOLBOX.md` (the scripts, the adapter interface),
  `extraction-protocol/tools/schema_probe.py` (good and broken samples for both schemas),
  the Hull Rupture scripts to generalise for Unity
- Acceptance: every check script exits 0 on the good samples and non-zero on each broken
  one; the adapter's `inventory` and `text` run on the target game's install within the
  600 second cap
- Scope: writes only under `~/hunt-re/extraction-protocol/`
- Out of scope: any game's delivery

### Dossier (stage 1), to `re-<slug>`

- Objective: the owner can judge from one page what <game> contains and what LootHole can
  get out of it
- Context: slug, Steam app id, `build_root`, the engine adapter's status, prior RTS
  project if any, the owner's own words about the game
- Acceptance: `delivery/dossier.json` passes `dossier_check.py`; `delivery/PLAN.md`
  rendered; the report as the `game-dossier` skill's last step gives it
- Scope: skill `game-dossier`; writes only under `~/hunt-re/<slug>/`, plus
  `extraction-protocol/engines/<engine>/` when the adapter is missing and you ask for it
- Out of scope: exporting any art, the web, the LootHole tree

### Adopt (stage 1 for a game extracted before the protocol), to `re-<slug>`

The dossier brief, plus:

- Context: the earlier write-up, the earlier outputs folder, the RTS project and goals,
  the earlier scripts, and the gaps to fill: what the site could not show, in the
  owner's or the loothole agent's words
- Scope: skill `game-dossier`, section "Adopt"; build `engines/<engine>/` from the earlier
  scripts when the engine has no adapter yet
- Acceptance adds: every plan step that converts earlier output names it in `reuses`, and
  every gap is a step of its own, or a row that says why not: `no` with `format: none` when
  the files hold none of it, otherwise `partial` or `unknown` with the next static step

### Revise (after G1 "revise"), to `re-<slug>`

The dossier brief, with the owner's note verbatim in Context and the skill's "Revise"
section named in Scope.

### Extraction (stage 4), to `re-<slug>`

- Objective: every object of <game> the approved plan lists, with all its art, numbers
  and text, in one delivery the site imports as is
- Context: the delivery path and this block, filled from `plan.md`:

```
## G1
- date: <YYYY-MM-DD>
- answer: "<the owner's words, verbatim>"
- dropped_steps: [<n>, ...]
- dropped_categories: [<id>, ...]
- tools_approved: [<name>, ...]
- decisions: <id>: <answer>; <id>: <answer>
- approved for every game: [<tool> <version>, ...]
```

- Acceptance: `manifest_check.py delivery/` passes; `delivery/preview/` built; the report
  in the order of SPEC.md, "The DONE report"
- Scope: skill `game-extract`; writes only under `~/hunt-re/<slug>/`; adds a line per
  tool in "approved for every game" to `extraction-protocol/APPROVED.md`
- Out of scope: the LootHole tree, the site's hero image, the game's fonts (the export
  fonts step is always in `dropped_steps`)

The owner, 2026-11-05: "We must not use game's own fonts." Sites keep LootHole's own open
fonts from `loothole/shared/fonts/`; no game font enters a delivery or a site tree.

### Rerun (stage 8), to `re-<slug>`

The extraction brief, with the new build id in Context, the skill's "Patch rerun"
section named in Scope, and the G1 block as it stands.

### Site fit (stage 2), to the loothole agent

```
# From the god orchestrator: <game> site fit
Read ~/hunt-re/<slug>/scratchpad/artifacts/loothole/PLAN.md and dossier.json (read
only). Write <state>/reports/loothole-<slug>-site-fit.md with exactly these headings,
then answer the owner in your session:
## Sections - which categories become site sections, which become one page each
## Unpacked - which Unpacked pages the dossier's facts support
## Skin - what the styling recipe can take from the files, what it lacks
## Site languages - for en, ru and zh: the file language used, or missing and who fills it
## Store against files - store languages against file_languages, demo against full
## Requests - plan steps to add or drop, each with its reason in one line
```

### Import (stage 6), to the loothole agent

```
# From the god orchestrator: <game> is ready to import
Delivery: ~/hunt-re/<slug>/scratchpad/artifacts/loothole/ (read only, copy what the
site needs into your own tree). The owner approved the preview: "<G2 answer>".
<the worker's DONE report counts, pasted>
Build the game's pages, then write <state>/reports/loothole-<slug>-import.md: what is
live on the demo, at which address, and every object or category that did not import.
Never use the game's own fonts: the site keeps LootHole's fonts from loothole/shared/fonts/.
```

### Re-import (stage 8), to the loothole agent

The import message, plus the diff path `delivery/diff/<old>-<new>.json` and "import the
changed objects only"; the report goes to `<state>/reports/loothole-<slug>-rerun.md`.

## Gates

AskUserQuestion takes one to four questions, each with two to four options, and Other is
always there for free text. Ask a one-item choice as yes or no; split a longer list into
questions of four, and into rounds when there are more than four questions.

| Gate | Show first, in text | Ask |
|---|---|---|
| G1 | the `PLAN.md` path, what is in the game, what can come out, the site-fit note's Sections and Requests | round 1: approve, revise, reject. On approve, one question per dossier decision, its options as written, its recommendation first |
| G2 | the preview path, objects with and without art, `guess` bindings, categories with empty values | approve, or redo some; on redo, which categories, four per question |
| G3 | the address from the import report, what did not import | ship, or a fix list through Other |

A decision answered "skip" or "no" on a step adds that step to `dropped_steps`; on a tool,
the tool stays out of `tools_approved` and every step that needs it is dropped.

## Per-game state in plan.md

```
## Extraction: <slug>
- stage: pick | tooling | dossier | site-fit | g1 | extracting | g2 | import | g3 | live | rerun | rejected
- worker: re-<slug>, seq <n>, last report <path>
- loothole pane: <pane id>
- build: <build_id>, kind <full|demo|...>, root <build_root>
- delivery: ~/hunt-re/<slug>/scratchpad/artifacts/loothole/
- g1: <date> "<answer>", the G1 block as sent
- g2: <date> "<answer>"
- import: <message file>, report <path>
- g3: <date> "<answer>"
- last rerun: <date>, <old>-<new>, <added>/<removed>/<changed>
```

Every line present; `-` until known. A new game is a new block.
