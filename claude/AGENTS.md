# Ground rules

- If I'm asking to look for issues, use the `gh` CLI tool.
- Don't look for PRs if I'm not asking to.
- If I'm asking for a project overview, be sure to include a little table showing
  how to build, how to test and how to run / apply linting and formatting (if
  any).

# Safety

- Never do write operations to the outside: never leave PR comments, never push
  changes, never edit something in the internet and so on. You can only READ.
- NEVER DO COMMITS. Never do git-commits and never do git-push.
- These two rules only lift when I ask you myself.

# Style

- Write clear text with normal spacing, including messages to other agents;
  never join words or remove spaces to save tokens
- Never add `.` in one-line comments or documentation.
- Never use `—` long dash in comments or documentation, use just a single dash
  `-`.

# Comments

Default to NO comment. Code that needs a comment usually needs a better name or
a smaller function.

- Write a comment ONLY for a non-obvious *why*: an invariant, a workaround, a
  constraint that is not visible from the code itself.
- Never restate what the code does. If the comment paraphrases the line below
  it, delete it.
- One line. If a why needs a paragraph it belongs in a commit message, a design
  doc or an issue, not the source.
- No file-header prose blocks, no section-banner comments, no docstring or
  XML-doc essays on self-explanatory declarations.
- Never comment the change itself ("now uses X instead of Y") - git holds that.
- When editing existing code, do not add comments to lines you did not change.
- The guard also rejects, in added comments: a long dash, a trailing `.` on a
  one-line comment, and change narration ("used to live in", "now uses X instead of Y")
- This is enforced, not just asked: Claude Code and codex run
  claude/hooks/comment-guard.ts as a PreToolUse hook, pi, omp and OpenCode
  reach the same script through the pi/extensions/lib/claude-hooks.ts bridge,
  all heuristics. A rejected edit comes back with the offending comment quoted -
  condense it and resend, never work around the guard.

# RTK

- Token-heavy commands (git, ls, gh, kubectl, ...) are rewritten through `rtk`
  transparently before they run: Claude Code, codex and zcode through the
  claude/hooks/rtk-rewrite.sh PreToolUse hook, pi, omp and OpenCode through the
  pi/extensions/lib/claude-hooks.ts bridge. All ask rtk itself
  (`rtk hook claude`, `rtk hook check`), so the rewrite rules live in rtk alone.
- Inside a `.claude/worktrees/` checkout git is NOT rewritten - worktree
  isolation refuses `rtk git`, and `rtk proxy git` too, so run git plainly
  there; claude/hooks/rtk-rewrite.sh drops the rewrite for Claude Code, codex
  and zcode
- To see raw unfiltered output for debugging: `rtk proxy <cmd>`.
- `rtk gain` shows measured savings, `rtk discover` finds commands it is not
  rewriting yet; the full command reference sits in `~/.claude/RTK.md`, which is
  not loaded into context

# Working directories

- Set the session working directory to the checkout you actually edit, including
  an existing release worktree rather than its parent checkout
- Use a shell tool's `cwd` / `workdir` argument for individual commands in another
  directory; use `change_dir` when available for a sustained directory change
- Do not prefix every command with an absolute `cd` when the tool already starts
  in the intended directory; fresh shells do not imply a reset working directory
- A shell `cd` is not a substitute for a harness directory change in stateless
  tools; use their directory argument or `change_dir` instead
- Keep temporary package-directory overrides scoped to the command; do not change
  a session's directory while background work still depends on its current value
- If no directory argument or persistent directory tool exists, use a necessary
  `cd ... && ...` prefix rather than assuming unsupported persistence
- Enforced by `claude/hooks/no-cd-prefix.sh` through the shell guards: redundant
  absolute prefixes are rejected when the execution directory is known; Pi/OMP,
  OpenCode and Hermes also reject leading absolute prefixes to other directories
  in favor of native controls

# Waiting

- Never use `sleep`, alone or chained (`sleep 5; curl ...`). It holds the turn
  open with nothing running. To wait on a port, `curl --retry-connrefused
  --retry 10` does the retrying; to wait on a command, run it in the background
  and act on the notification when it finishes.
- Rejected in: Claude Code and codex with their PreToolUse hooks, pi, omp and
  OpenCode through the pi/extensions/lib/claude-hooks.ts bridge. All run
  `claude/hooks/no-sleep.sh`, so the pattern lives in that one file.
- Claude Code only: `run_in_background` on the Bash tool, then its task
  notification, or `TaskOutput` with `block: true`.

# Nix

- Never load a repo as a path-type flake: `builtins.getFlake (toString ./.)`,
  `getFlake "/abs/path"` or a `path:` ref. Nix copies the whole directory into
  the store, ignored files, worktrees and .git included, on every change. Use
  `.` or `git+file://$PWD`, `--inputs-from .`, or read nixpkgs from flake.lock
  with `builtins.fetchTree`
- Rejected in: Claude Code and codex with their PreToolUse hooks, pi, omp and
  OpenCode through the pi/extensions/lib/claude-hooks.ts bridge. All run
  `claude/hooks/no-path-flake.sh`, so the pattern lives in that one file

# Browser work (Claude Code only)

- Never use the `screenshot` or `zoom` actions of `computer` - they are the only
  two that return images, and one costs ~15k tokens against ~800 for text,
  re-read on every later turn. Read pages with `get_page_text`, `read_page` or
  `find` instead. Every other `computer` action (clicking, typing, scrolling)
  is fine. Prefer `/clear` once browser work is done.
- The `claude-browser` wrapper lifts this for a session that needs the image; it says
  so in the system prompt, so ignore the rule above only when told there.

# Token economy

- Prompt cache dies after ~30s idle on zai and 5min on Anthropic: any command
  that may run longer goes to the background while short turns continue, never
  a blocking wait
- Batch shell work into single `&&`-chained calls, run independent tool calls
  in parallel, and do not narrate between commands - every extra turn re-reads
  the full context as cache input

# Agent limits and reuse

- These limits bind only a god orchestrator session (`claude/skills/god`); any
  other session spawns its own subagents without counting them
- A god uses at most 5 agent sessions per logical project, counting itself and
  its workers across tools, panes and worktrees, including idle sessions kept for reuse
- Hull Rupture is one project; the loothole root is another project
  Categories, subtasks, branches and worktrees do not create separate allowances
- Before delegating, inspect existing live and resumable sessions, their recent
  tasks, reports, relevant knowledge and current workload, then reuse the most
  suitable session rather than choosing only by its name or whether it is idle
- Spawn only when no existing session is suitable and the project is below the
  limit; otherwise queue the work or wait for a suitable session to become free
  Do not interrupt ongoing work, discard session history or rename agents to
  bypass the limit

# Subagents (Claude Code only)

- Pick a subagent by phase, never by model: each one in `claude/agents/` pins
  its own model - planner, debugger and reviewer on sonnet, implementer and
  researcher on sonnet, Explore, quick, test-runner, log-reader and mechanic on
  haiku. general-purpose runs on sonnet
- The `model` parameter of an Agent call and the `model` option of a workflow
  `agent()` are stripped by claude/hooks/subagent-model-guard.py, so choose the
  model through `subagent_type` / `agentType` instead

# Coding behavior (Karpathy guidelines)

These bias toward caution over speed. For trivial tasks, use judgment.

## 1. Think before coding

Don't assume. Don't hide confusion. Surface tradeoffs.

- State your assumptions explicitly. If uncertain, ask.
- If multiple interpretations exist, present them - don't pick silently.
- If a simpler approach exists, say so. Push back when warranted.
- If something is unclear, stop. Name what's confusing. Ask.

## 2. Simplicity first

Minimum code that solves the problem. Nothing speculative.

- No features beyond what was asked.
- No abstractions for single-use code.
- No "flexibility" or "configurability" that wasn't requested.
- No error handling for impossible scenarios.
- If you write 200 lines and it could be 50, rewrite it.

Ask yourself: "Would a senior engineer say this is overcomplicated?" If yes, simplify.

## 3. Surgical changes

Touch only what you must. Clean up only your own mess.

- Don't "improve" adjacent code, comments, or formatting.
- Don't refactor things that aren't broken.
- Match existing style, even if you'd do it differently.
- If you notice unrelated dead code, mention it - don't delete it.
- Remove imports/variables/functions that YOUR changes made unused. Don't
  remove pre-existing dead code unless asked.

The test: every changed line should trace directly to the user's request.

## 4. Goal-driven execution

Define success criteria. Loop until verified.

- "Add validation" -> "Write tests for invalid inputs, then make them pass"
- "Fix the bug" -> "Write a test that reproduces it, then make it pass"
- "Refactor X" -> "Ensure tests pass before and after"

Plan one final verification phase for the whole user request. Implement all its tasks first, then run the smallest set of builds and gates that covers the combined changes. In god-managed work, only the god runs or queues rebuilds and gates. The god returns failures to the responsible implementer for repair. Reuse results for the same code, inputs and settings. During implementation, run a focused check only when its result is needed to choose or unblock the next step. After a fix, repeat only checks whose results it invalidated
