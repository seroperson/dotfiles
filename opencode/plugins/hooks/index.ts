import { join, resolve } from "node:path"
import { Plugin } from "@opencode/plugin"
import { denyReason, guard, HOOKS, peak, run, type Guard } from "./claude-hooks.ts"

type Input = Record<string, unknown>

// the patch tool speaks Codex's envelope, so Codex's splitter feeds it to the same edit guards
const PATCH_GUARD: Guard = { argv: ["python3", join(HOOKS, "codex-edit-guard.py")], timeout: 20_000 }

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
        const { reason, command: rewritten } = await guard("bash", { command }, cwd, true)
        if (reason) throw new Error(reason)
        if (rewritten && rewritten !== command) event.input = { ...input, command: rewritten }
        const id = await atuin(["history", "start", "--author", "opencode", "--author-kind", "agent", "--", rewritten ?? command], cwd)
        if (id) history.set(event.id, id)
        return
      }

      if (tool === "edit" || tool === "write") {
        if (typeof input.path !== "string") return
        const file_path = resolve(base, input.path)
        const tool_input = tool === "write"
          ? { file_path, content: input.content }
          : { file_path, old_string: input.oldString, new_string: input.newString }
        const { reason } = await guard(tool, tool_input, base, true)
        if (reason) throw new Error(reason)
        return
      }

      if (tool === "patch" && typeof input.patchText === "string") {
        const reason = await denyReason(PATCH_GUARD, { tool_name: "apply_patch", tool_input: { command: input.patchText }, cwd: base }, base)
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
    const peakHook = await ctx.session.hook("model.request", async (event) => {
      const reason = await peak(event.model.providerID, event.baseURL ?? "", event.model.modelID ?? "", base)
      if (reason) throw new Error(reason)
    })

    return () => {
      void before.dispose()
      void after.dispose()
      void peakHook.dispose()
    }
  },
})
