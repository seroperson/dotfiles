# Ground rules

- If I'm asking to look for issues, use the `gh` CLI tool.
- Don't look for PRs if I'm not asking to.
- If I'm asking for a project overview, be sure to include a little table showing
  how to build, how to test and how to run / apply linting and formatting (if
  any).
- If LSP is available, consider using it when acceptable.

# Safety

- Never do write operations to the outside: never leave PR comments, never push
  changes, never edit something in the internet and so on. You can only READ.
- NEVER DO COMMITS. Never do git-commits and never do git-push.
- These two rules only lift when I ask you myself.

# Style

- Never add `.` in one-line comments or documentation.
- Never use `—` long dash in comments or documentation, use just a single dash
  `-`.

# RTK

- Token-heavy commands (git, ls, gh, kubectl, ...) are rewritten through `rtk`
  transparently before they run, in both agents: Claude Code does it with its
  PreToolUse hook, pi with the pi/extensions/rtk-rewrite.ts extension. Both ask
  rtk itself (`rtk hook check`), so the rewrite rules live in rtk alone.
- To see raw unfiltered output for debugging: `rtk proxy <cmd>`.

# Browser work (Claude Code only)

- Never use the `screenshot` or `zoom` actions of `computer` - they are the only
  two that return images, and one costs ~15k tokens against ~800 for text,
  re-read on every later turn. Read pages with `get_page_text`, `read_page` or
  `find` instead. Every other `computer` action (clicking, typing, scrolling)
  is fine. Prefer `/clear` once browser work is done.
- The `claudexs` wrapper lifts this for a session that needs the image; it says
  so in the system prompt, so ignore the rule above only when told there.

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

For multi-step tasks, state a brief plan: each step paired with a verify
check.

# RTK - Rust Token Killer

**Usage**: Token-optimized CLI proxy (60-90% savings on dev operations)

## Meta Commands (always use rtk directly)

```bash
rtk gain              # Show token savings analytics
rtk gain --history    # Show command usage history with savings
rtk discover          # Analyze Claude Code history for missed opportunities
rtk proxy <cmd>       # Execute raw command without filtering (for debugging)
```

## Installation Verification

```bash
rtk --version         # Should show: rtk X.Y.Z
rtk gain              # Should work (not "command not found")
which rtk             # Verify correct binary
```

⚠️ **Name collision**: If `rtk gain` fails, you may have reachingforthejack/rtk (Rust Type Kit) installed instead.

## Hook-Based Usage

All other commands are automatically rewritten by the Claude Code hook.
Example: `git status` → `rtk git status` (transparent, 0 tokens overhead)

Refer to CLAUDE.md for full command reference.
