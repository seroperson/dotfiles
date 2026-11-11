# Extraction pipeline

The LootHole extraction playbook lives in the pekingese-showdown repo (the owner, 2026-11-09: "it's
incorrect that we're saving loothole-related .md instructions (like extraction pipelines and etc) to some
out-of-repo files. They must be in our repo or in hunt-re"): the project skill
`.agents/skills/loothole-extraction/SKILL.md` (also reachable as `.claude/skills/loothole-extraction/`).
Until it lands on `main`, read it in the release worktree
`~/Development/pekingese/pekingese-showdown/.claude/worktrees/release-silent-raven/`. The protocol itself
is `~/hunt-re/extraction-protocol/`, worked on in `~/hunt-re/.claude/worktrees/release-silent-raven/` by
every extractor, with one shared toolkit per engine under `extraction-protocol/engines/`
