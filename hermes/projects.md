# Projects

## Claude Code repos

The repos below are written for Claude Code, which loads their instructions on its own. You get a
repo's root `CLAUDE.md` only when started in that exact directory, and never from Telegram, so read
the files named below yourself before you act, and run commands from the repo root. Translate as you
read:

- `Read` / `Bash` / `Edit` are your `read_file` / `terminal` / `patch`; "use the X skill" is `skill_view` X; a subagent or the `Agent` tool is `delegate_task`
- `.claude/rules/*.md` are area rules Claude Code loads by their `paths:` frontmatter; before editing a file, read every rule whose `paths:` match it
- A slash command such as `/opsx:archive` is the file `.claude/commands/opsx/archive.md`: read it and follow it, with `$ARGUMENTS` standing for what the user asked
- `EnterWorktree` is a plain `cd` into the worktree; `WebSearch` / `WebFetch` are your `web_search` / `web_extract`
- Claude Code hooks do not run for you; skip steps that only manage them

## pekingese-showdown

`~/Development/pekingese/pekingese-showdown`: the Bayou Ledger (Hunt: Showdown tracker), the Bayou Index (wiki) and the production that runs them

- For any task about it, read its `CLAUDE.md` first, unless it is already in your project context
- Before anything about production, the cluster, CI, deploys, the database, monitoring or secrets, read `INFRA.md`: it is the only reference for how to reach them, so never work from memory
- `billing-service/`, `data-service/` and `wiki/` have their own `CLAUDE.md`; read the one for the area you work in
- Its skills (check-production, commit, worktree-*, docs-edit, locale, seo-*) are in your skill list and assume the repo root as working directory

## pekingese-cluster

`~/Development/pekingese/pekingese-cluster`: the Flux GitOps config for that production k3s node. Read its `CLAUDE.md` and `README.md` before touching it; every commit to `master` is a production change
