# Routing

Edit freely, this file is the routing policy. It is read live: `herd spawn` resolves profiles and limits
from it on every call, and the god re-reads it (`herd routing`) before planning workers, so an edit
applies to the next spawn without restarting anything. `herd routing --check` validates it, and the
`god` launcher refuses to start on a broken table. In Rules the first matching row wins; the user can
override any row in plain words for a single task.

## Profiles

`Kind` is a `herdr agent start --kind` value, `Args` are the agent's own CLI flags in backticks (claude
and codex profiles must pin `--model`), `Max` caps live workers of that profile (blank = only the global limit).

| Profile | Kind | Args | Max | Use for |
|---|---|---|---|---|
| opus | claude | `--model opus` | 2 | the hardest work, the one that needs real thinking: design, ambiguous bugs, hard or cross-cutting changes, infra (plan window, expensive) |
| sonnet | claude | `--model sonnet` | | review of every diff and report, and UI work (plan window) |
| pi | pi | `--model zai/glm-5.3-flash` | | reverse engineering, features and fixes with a clear spec, dotfiles, scripted procedures, scouting, summarizing, quick checks, bulk mechanical edits such as renames and i18n sweeps (per token, cheapest) |
| pigo | pi | `--model opencode-go/beam-free --thinking xhigh -e /home/seroperson/.dotfiles/pi/extensions-opt/no-root-scan.ts` | | pi on OpenCode Go (the `pigo` launcher), on trial (owner, 2026-11-10: "I've introduced `pigo`. Let's add it to the routing"): research and audits that need long reasoning, read-only until it proves itself; beam-free reads no images, so the brief names text checks instead of looking at pictures. `no-root-scan.ts` blocks its habit of searching from `/`, for this profile only |
| sol | codex | `--model gpt-6.1-sol` | | the codex god's and codex's own default: near-Astra at a fifth of the price, long-running implementation where an OpenAI take is wanted |
| luna | codex | `--model gpt-6-luna` | | codex's cheapest: summarizing, extraction, focused mechanical coding in volume |
| sol-re | codex | `--model gpt-6.1-sol -c 'mcp_servers.re-tracking.command="node"' -c 'mcp_servers.re-tracking.args=["/home/seroperson/hunt-re/re-tracking-system/mcp.js"]' -c 'mcp_servers.ghidra-mcp.command="/home/seroperson/hunt-re/.venv/bin/python"' -c 'mcp_servers.ghidra-mcp.args=["/home/seroperson/hunt-re/tools/ghidra-mcp-stdio"]' -c 'projects."/home/seroperson/hunt-re".trust_level="trusted"'` | | sol for hunt-re research: adds the RTS and Ghidra MCP servers hunt-re's `.mcp.json` gives the other agents (codex reads neither `.mcp.json` nor CLAUDE.md, so the brief names `~/hunt-re/CLAUDE.md` and the skill files) |

## Rules

`Where`: `inline` (no worker), `tab` (shared checkout, read-only roles unless the row says otherwise),
`worktree` (own checkout and branch, for anything that writes). `read-only` means `herd send --read-only`.

| When the task is | Profile | Where | Review by |
|---|---|---|---|
| a lookup or question answerable within one turn | - | inline: god or its Agent tool | - |
| pekingese-cluster change (claude only: infra stays off third-party providers) | opus | worktree named after the showdown one (cluster card), `--env KUBECONFIG=/dev/null` | user |
| reverse engineering, e.g. hunt-re static RE on one target dir (owner, 2026-11-09: "Now use PI for RE tasks") | pi | tab in `~/hunt-re`, writes; a second writer on another target needs `herd send --force` | - |
| architecture or design decision, ambiguous bug, perf investigation | opus | tab, read-only | - |
| hard or cross-cutting change that needs design thinking | opus | worktree | sonnet |
| UI work in pekingese-showdown (brief names the `ui-design` skill) | sonnet | worktree | sonnet |
| review of a diff, or a worker's report checked against its evidence | sonnet | tab, read-only | - |
| exploration, "where / how is X", summarizing docs or logs | pi | tab, read-only | - |
| large mechanical change across many files (rename, i18n) | pi | worktree | sonnet |
| routine low-priority work that follows a written procedure (a project skill or checklist: close, ship, gates, audit, cleanup) | pi | where the procedure runs: its worktree, or a tab | - |
| dotfiles change | pi | worktree (main checkout edits go live) | sonnet |
| feature or fix with a clear spec | pi | worktree | sonnet |

## Limits

Limits count the workers of one god (one project); gods of other projects count their own.

| Limit | Value |
|---|---|
| live workers | 4 |

- Above a limit `herd spawn` refuses; ask the user, and only on their yes pass `--over-limit`
- One writing worker per working tree; parallel writers each get a worktree
- Anything non-trivial gets the review its row names from an independent worker, never its author; reuse an eligible idle reviewer before spawning
- Follow-ups in the same area go to the idle worker that already has the context; unrelated work gets a
  fresh worker
