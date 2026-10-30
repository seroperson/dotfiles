const [apiBrief, localMap, comparison] = await runs.all([
  {
    key: "pi_ask_ui_api",
    label: "Research pi interactive-question APIs",
    agent: "researcher",
    task: `Objective: produce an evidence-backed API brief for building a Pi coding-agent extension that lets the model ask the user questions interactively, replicating Claude Code's AskUserQuestion UX. Inspect sources directly; do not assume.

Authoritative sources to inspect:
- https://pi.dev/docs/latest/extensions and https://pi.dev/docs/latest/tui (official docs)
- GitHub repo earendil-works/pi: packages/coding-agent/docs/extensions.md, packages/coding-agent/docs/tui.md, packages/coding-agent/docs/rpc-extension-ui.md
- Official example: packages/coding-agent/examples/extensions/question.ts (confirmed present at commit 209bc7b9; also check main branch) and examples/extensions/README.md
- Reference behavior to replicate: Claude Code AskUserQuestion - https://code.claude.com/docs/en/tools-reference.md, github.com/anthropics/claude-code issue 10346, and anthropics/claude-code plugins/plugin-dev/skills/command-development/references/interactive-commands.md

Questions to answer with exact quotes or signatures:
1. Exact signatures of ctx.ui.select, ctx.ui.input, ctx.ui.confirm, ctx.ui.custom: parameters, return values, cancel/escape semantics, timeout support.
2. How pi.registerTool works for a model-callable question tool: TypeBox parameter schema, execute() arguments, required result shape (content + details), and the exposure option (direct vs model-only) and when each fits.
3. Which UI methods work in which host mode: interactive TUI, RPC (extension_ui_request protocol, ctx.hasUI), and headless/JSON/print modes with no UI. What guards do docs recommend (ctx.mode === "tui", ctx.hasUI)?
4. Can a tool's execute() await interactive UI? Cite the official question.ts example structure and any abort/cancellation handling.
5. Claude Code AskUserQuestion behavior spec: how many questions (1-4?), options with label and description, Other/free-text input, multiSelect, header, and what the tool result conveys back to the model.

Deliverable: a concise brief with exact signatures, a minimal working code sketch for pi, a source link for every claim, per-item confidence, and gaps. Read-only; no file edits.`,
  },
  {
    key: "local_pi_setup",
    label: "Scout local pi extension setup",
    agent: "scout",
    cwd: "/home/seroperson/.dotfiles",
    task: `Objective: map the local Pi installation and the dotfiles repo so a new "ask user question interactively" extension can be placed and built correctly. Read-only recon; inspect files directly.

Context: the pi binary resolves to /home/seroperson/.dotfiles/pi/pi. Per pi docs, extensions load from ~/.pi/agent/extensions and project extension dirs; npm-managed pi packages live under ~/.pi/agent/npm/node_modules.

Investigate:
1. ~/.pi/agent layout: extensions/ contents, settings.json (which extensions are registered/loaded, including paths pointing into the dotfiles repo), and npm/node_modules - is @earendil-works/pi-coding-agent or @earendil-works/pi-tui importable there (check package.json versions)? Is typebox available?
2. /home/seroperson/.dotfiles/pi/: what is version controlled (wrapper script, extensions, settings), how it gets installed into ~/.pi/agent (symlinks, stow, install script). List the repo layout and any README.
3. Locate the pi extensions living in the dotfiles repo (AGENTS.md references pi/extensions/comment-guard.ts, rtk-rewrite.ts, no-sleep.ts, no-path-flake.ts): note their structure, imports from @earendil-works packages, and export shape as patterns to follow. Give file paths and line ranges.
4. Run pi --version and report it; note anything suggesting API level (jiti TypeScript loading, package.json for deps).
5. Recommend where a new single-file extension should live so it is both loaded by pi and version-controlled in dotfiles, based strictly on existing patterns found - not assumptions.

Repo style constraints that affect authoring: comments only for non-obvious why, single line, no long dash, no trailing period. Note anything else that constrains extension authoring.

Deliverable: compressed map with exact paths, versions, import availability, evidence-based placement recommendation, patterns found, gaps. No edits.`,
  },
  {
    key: "approach_compare",
    label: "Compare existing ask-user extensions",
    agent: "researcher",
    task: `Objective: compare real-world implementations of Claude Code AskUserQuestion-style interactive question extensions for the Pi coding agent (earendil-works/pi) and recommend one approach. Inspect sources directly.

Implementations to inspect:
1. Official example in earendil-works/pi: packages/coding-agent/examples/extensions/question.ts (uses ctx.ui.select plus an inline editor for free text; single question). Fetch the full code and summarize structure and UX.
2. github.com/iurysza/pi-extensions: packages/pi-ext/extensions/ask-user-question/ - index.ts imports AskUserQuestionComponent from ./component.ts plus schema.ts and registers a tool named ask_user_question supporting 1-4 questions. Fetch index.ts, component.ts, schema.ts; assess UX (multi-question flow, option descriptions, Other free text, navigation), code size, and which pi APIs it uses (ctx.ui.custom vs select).
3. github.com/introspection-org/recipes: docs/interactions.md - an askUserQuestion()/askUserApproval() contract meant to work across Pi hosts (local TUI, RPC, headless). Summarize the contract and whether it is usable standalone.
4. Pi package mechanism: pi.dev docs on packages / earendil-works/pi packages.md - what installing a third-party extension package entails.

Compare along: fidelity to Claude Code UX (multi-question, option label+description, Other free text, multiSelect), graceful degradation in RPC/headless modes (ctx.hasUI / ctx.mode guards), code size and maintenance burden (own small file vs depending on a third-party repo), tool schema quality (TypeBox, model-facing description guidance), transcript rendering (renderCall/renderResult), cancellation/abort behavior, and risk of drift with pi API versions.

Deliverable: a comparison table plus a clear recommendation (write a minimal own extension vs install a third-party package) with source links, confidence, and gaps. Read-only; no edits.`,
  },
]);

return { apiBrief, localMap, comparison };
