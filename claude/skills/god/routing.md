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
| sonnet | claude | `--model sonnet` | | review of every diff and report, and UI work (plan window) |
| pi | pi | `--model zai/glm-5.4` | | GLM-5.4 on the Z.AI coding plan (owner, 2026-11-11: "Stop all deepseek agents. Switch to GLM on z.ai"): every new worker - reverse engineering, features and fixes with a clear spec, dotfiles, scripted procedures, scouting, summarizing, quick checks, bulk mechanical edits. GLM-5.4 reads images, which poster and contact-sheet checks need |
| pigo | pi | `--model opencode-go/beam-free --thinking xhigh -e /home/seroperson/.dotfiles/pi/extensions-opt/no-root-scan.ts` | | pi on OpenCode Go (the `pigo` launcher), on trial (owner, 2026-11-10: "I've introduced `pigo`. Let's add it to the routing"): research and audits that need long reasoning, read-only until it proves itself; beam-free reads no images, so the brief names text checks instead of looking at pictures. `no-root-scan.ts` blocks its habit of searching from `/`, for this profile only |
| pigl | pi | `--model opencode-go/glm-5.3-flash` | | GLM-5.3-flash on OpenCode Go (owner, 2026-11-11: "Paused work - continue it on opencode-go GLM workers"; "When z.ai tokens are exausted and we're on glm, switch to glm on opencode-go"): no peak pricing on Go for GLM, reads images. Same work as pi |
| pids | pi | `--model opencode-go/deepseek-v4.1-flash` | | DeepSeek V4.1 Flash on OpenCode Go under pi, for the provider schedule in agents.md (off-peak DeepSeek windows); reads images. Same work as pi |
| oczen | opencode | `--auto` | | OpenCode on Zen's free DeepSeek V4.1 Flash, 200k context, usable only through OpenCode (owner, 2026-11-26: "Restart few GLM-5.4 agents on free deepseek opencode"; before that 2026-11-11 "Stop all deepseek agents. Switch to GLM on z.ai"). Spawn with `--env 'OPENCODE_CONFIG_CONTENT={"model":"opencode/deepseek-v4.1-flash-free"}'`. OpenCode 2.3.2 opens a What's new dialog at first start, which hides the composer and makes `herd send` refuse: send `herdr pane send-keys <pane> escape` first. Sits outside the provider schedule |
| astra | codex | `--model gpt-6.2-astra` | 2 | codex's strongest (owner, 2026-11-13: "use astra and sol instead of opus and sonnet"): the work that used to go to opus |
| astra-high | codex | `--model gpt-6.2-astra -c model_reasoning_effort="high"` | | Astra with explicitly selected high reasoning |
| sol | codex | `--model gpt-6.2-sol` | | the codex god's and codex's own default: near-Astra at a fifth of the price; since 2026-11-13 also the work that used to go to sonnet (review, UI, implementation) |
| sol-high | codex | `--model gpt-6.2-sol -c model_reasoning_effort="high" -c 'mcp_servers.re-tracking.command="node"' -c 'mcp_servers.re-tracking.args=["/home/seroperson/hunt-re/re-tracking-system/mcp.js"]' -c 'mcp_servers.ghidra-mcp.command="/home/seroperson/hunt-re/.venv/bin/python"' -c 'mcp_servers.ghidra-mcp.args=["/home/seroperson/hunt-re/tools/ghidra-mcp-stdio"]' -c 'projects."/home/seroperson/hunt-re".trust_level="trusted"'` | | hunt-re speedup worker with high reasoning, RTS and Ghidra |
| sol-re | codex | `--model gpt-6.2-sol -c 'mcp_servers.re-tracking.command="node"' -c 'mcp_servers.re-tracking.args=["/home/seroperson/hunt-re/re-tracking-system/mcp.js"]' -c 'mcp_servers.ghidra-mcp.command="/home/seroperson/hunt-re/.venv/bin/python"' -c 'mcp_servers.ghidra-mcp.args=["/home/seroperson/hunt-re/tools/ghidra-mcp-stdio"]' -c 'projects."/home/seroperson/hunt-re".trust_level="trusted"'` | | sol for hunt-re research: adds the RTS and Ghidra MCP servers hunt-re's `.mcp.json` gives the other agents (codex reads neither `.mcp.json` nor CLAUDE.md, so the brief names `~/hunt-re/CLAUDE.md` and the skill files) |

## Rules

`Where`: `inline` (no worker), `tab` (shared checkout, read-only roles unless the row says otherwise),
`worktree` (own checkout and branch, for anything that writes). `read-only` means `herd send --read-only`.

| When the task is | Profile | Where | Acceptance by |
|---|---|---|---|
| a lookup or question answerable within one turn | - | inline: god or its Agent tool | - |
| pekingese-cluster change (claude only: infra stays off third-party providers; a brief to any non-claude worker names `~/Development/pekingese/pekingese-cluster` as off limits, since a pi reviewer read it "for consistency" on 2026-11-12) | sonnet | worktree named after the showdown one (cluster card), `--env KUBECONFIG=/dev/null` | user |
| reverse engineering, e.g. hunt-re static RE on one target dir (owner, 2026-11-11: "Use oczen (RE work) agents") | pi | tab in `~/hunt-re`, writes; a second writer on another target needs `herd send --force` | - |
| architecture or design decision, the plan of a task | - | inline: the god plans it (SKILL.md, Planning) | - |
| ambiguous bug, perf investigation (facts for the god's plan) | astra | tab, read-only | - |
| hard or cross-cutting change that needs design thinking | astra | worktree | god |
| UI work in pekingese-showdown (brief names the `ui-design` skill) | sol | worktree | god |
| separate review explicitly requested by the owner | sol | tab, read-only | god |
| exploration, "where / how is X", summarizing docs or logs | pi | tab, read-only | - |
| large mechanical change across many files (rename, i18n) | pi | worktree | god |
| routine low-priority work that follows a written procedure (a project skill or checklist: close, ship, gates, audit, cleanup) | pi | where the procedure runs: its worktree, or a tab | - |
| dotfiles change | pi | worktree (main checkout edits go live) | god |
| feature or fix with a clear spec | pi | worktree | god |

## Limits

Limits count the workers of one god (one project); gods of other projects count their own.

| Limit | Value |
|---|---|
| live workers | 4 |

- At the limit, reuse an eligible worker or queue the task. Use `--over-limit` only for an explicit limit exception
- One writing worker per working tree; parallel writers each get a worktree
- Apply the single task-owner rule in SKILL.md when routing investigation, implementation and review
- Follow-ups in the same area go to the idle worker that already has the context; unrelated work gets a
  fresh worker
