import { execFile } from "node:child_process"
import { homedir } from "node:os"
import { basename, join, resolve } from "node:path"
import { Plugin } from "@opencode/plugin"

const HOOKS = join(homedir(), ".claude", "hooks")

type Input = Record<string, unknown>
type Guard = { argv: string[]; timeout: number; failClosed?: boolean }

const SHELL_GUARDS: Guard[] = [
  // fails closed like pi/extensions/dcg-guard.ts, the rest fail open
  { argv: [join(HOOKS, "dcg-guard.sh"), "--native-dir"], timeout: 10_000, failClosed: true },
  { argv: [join(HOOKS, "no-sleep.sh")], timeout: 5_000 },
  { argv: [join(HOOKS, "no-path-flake.sh")], timeout: 5_000 },
  { argv: [join(HOOKS, "bg-chain-guard.sh")], timeout: 5_000 },
]
const EDIT_GUARDS: Guard[] = [
  { argv: ["bun", join(HOOKS, "comment-guard.ts")], timeout: 5_000 },
  { argv: [join(HOOKS, "no-path-flake.sh")], timeout: 5_000 },
]
// the patch tool speaks Codex's envelope, so Codex's splitter feeds it to the same edit guards
const PATCH_GUARD: Guard = { argv: ["python3", join(HOOKS, "codex-edit-guard.py")], timeout: 20_000 }
const PEAK_GUARD = join(HOOKS, "peak-guard.sh")

function run(argv: string[], stdin: string, cwd: string, timeout: number) {
  return new Promise<{ ok: boolean; stdout: string }>((done) => {
    const child = execFile(argv[0], argv.slice(1), { cwd, timeout }, (error, stdout) =>
      done({ ok: !error, stdout: String(stdout) }),
    )
    // a guard that exits before reading stdin raises EPIPE, which would escape this promise
    child.stdin?.on("error", () => {})
    child.stdin?.end(stdin)
  })
}

async function verdict(guard: Guard, payload: object, cwd: string) {
  const { ok, stdout } = await run(guard.argv, JSON.stringify(payload), cwd, guard.timeout)
  if (ok && !stdout.trim()) return undefined
  try {
    const hook = JSON.parse(stdout)?.hookSpecificOutput
    if (hook?.permissionDecision === "deny") return String(hook.permissionDecisionReason ?? `${basename(guard.argv.at(-1)!)} blocked the call`)
  } catch {}
  return guard.failClosed ? `${basename(guard.argv.at(-1)!)} gave no usable verdict` : undefined
}

async function firstDeny(guards: Guard[], payload: object, cwd: string) {
  const reasons = await Promise.all(guards.map((guard) => verdict(guard, payload, cwd)))
  return reasons.find(Boolean)
}

async function rtkRewrite(command: string, cwd: string) {
  // rtk's resolver stops at the first newline, so multi-line scripts pass through like in the Claude hook
  if (command.includes("\n")) return undefined
  const { ok, stdout } = await run(["rtk", "hook", "check", command], "", cwd, 2_000)
  return ok ? stdout.trim() || undefined : undefined
}

async function atuin(args: string[], cwd: string) {
  const { ok, stdout } = await run(["atuin-agents", ...args], "", cwd, 10_000)
  return ok ? stdout.trim() || undefined : undefined
}

function exitCode(event: { status: string; result?: unknown }) {
  if (event.status !== "completed") return 1
  const result = event.result as { structured?: { exit?: unknown }; metadata?: { exit?: unknown } } | undefined
  const exit = result?.structured?.exit ?? result?.metadata?.exit
  return typeof exit === "number" ? exit : 0
}

export default Plugin.define({
  id: "seroperson.hooks",
  async setup(ctx) {
    const base = ctx.location.directory
    const history = new Map<string, string>()

    const before = await ctx.tool.hook("execute.before", async (event) => {
      const tool = event.tool.replace(/^opencode\.tool\./, "")
      const input = (event.input ?? {}) as Input

      if (tool === "shell") {
        const command = typeof input.command === "string" ? input.command : ""
        if (!command.trim()) return
        const cwd = resolve(base, typeof input.workdir === "string" ? input.workdir : ".")
        const reason = await firstDeny(SHELL_GUARDS, { tool_name: "Bash", tool_input: { command }, cwd }, cwd)
        if (reason) throw new Error(reason)
        const rewritten = await rtkRewrite(command, cwd)
        const ran = rewritten ?? command
        if (rewritten && rewritten !== command) event.input = { ...input, command: rewritten }
        const id = await atuin(["history", "start", "--author", "opencode", "--author-kind", "agent", "--", ran], cwd)
        if (id) history.set(event.id, id)
        return
      }

      if (tool === "edit" || tool === "write") {
        if (typeof input.path !== "string") return
        const file_path = resolve(base, input.path)
        const tool_input = tool === "write"
          ? { file_path, content: input.content }
          : { file_path, old_string: input.oldString, new_string: input.newString }
        const reason = await firstDeny(EDIT_GUARDS, { tool_name: tool === "write" ? "Write" : "Edit", tool_input, cwd: base }, base)
        if (reason) throw new Error(reason)
        return
      }

      if (tool === "patch" && typeof input.patchText === "string") {
        const reason = await verdict(PATCH_GUARD, { tool_name: "apply_patch", tool_input: { command: input.patchText }, cwd: base }, base)
        if (reason) throw new Error(reason)
      }
    })

    const after = await ctx.tool.hook("execute.after", async (event) => {
      const id = history.get(event.id)
      if (!id) return
      history.delete(event.id)
      await atuin(["history", "end", id, "--exit", String(exitCode(event))], base)
    })

    // fires before every model call, so a run on DeepSeek or z.ai stops at its first request inside peak hours
    const peak = await ctx.session.hook("model.request", async (event) => {
      const { ok, stdout } = await run([PEAK_GUARD, event.model.providerID, event.baseURL ?? ""], "", base, 5_000)
      if (ok && stdout.trim()) throw new Error(stdout.trim())
    })

    return () => {
      void before.dispose()
      void after.dispose()
      void peak.dispose()
    }
  },
})
