// Coloured status line for opencode's prompt row.
//
// Renders, in the session_prompt_right / home_prompt_right slot:
//   .dotfiles ⎇ wt | 8.5K (1%) | 5h: 1% | 1w: 6%
// Layout and thresholds follow claude/statusline.py so both agents read alike.
//
// The context indicator is duplicated here deliberately: opencode renders its
// own copy in a hardcoded row of component/prompt/index.tsx that carries no
// plugin slot, so it cannot be moved or hidden - only added alongside.
//
// Deliberately dependency-free apart from node:child_process: opencode installs
// a Bun module-resolution hook before importing plugin files, so the bare
// imports below resolve to the running TUI's own instances.

import { createElement, insertNode, setProp, insert, effect, createComponent } from "@opentui/solid"
import { createSignal, onCleanup } from "solid-js"
import { execFileSync } from "node:child_process"
import { basename, resolve } from "node:path"

const ZAI_QUOTA = "https://api.z.ai/api/monitor/usage/quota/limit"
const DEEPSEEK_BALANCE = "https://api.deepseek.com/user/balance"
const REFRESH_MS = 60_000
// same thresholds as claude/statusline.py, so both agents colour alike
const PCT_HIGH = 80
const PCT_MEDIUM = 50
const BALANCE_LOW = 5
const BALANCE_MEDIUM = 20
// z.ai describes each window as a {unit, number} pair; 3 = hours, 6 = weeks
const ZAI_UNITS = { 3: "h", 6: "w" }
const MAX_PARTS = 2

/** verbatim copy of packages/tui/src/util/locale.ts, so 8500 reads "8.5K" here too */
function formatNumber(num) {
  if (num >= 1000000) return (num / 1000000).toFixed(1) + "M"
  if (num >= 1000) return (num / 1000).toFixed(1) + "K"
  return num.toString()
}

async function fetchZai() {
  const key = process.env.ZAI_API_KEY
  if (!key) return []
  const res = await fetch(ZAI_QUOTA, { headers: { Authorization: `Bearer ${key}` } })
  if (!res.ok) return []
  const body = await res.json()
  // matched on unit, not type: plans report TOKENS_LIMIT or CREDIT_LIMIT for
  // the same windows, which is what breaks other readers
  return (body?.data?.limits ?? [])
    .filter((l) => ZAI_UNITS[l.unit])
    .sort((a, b) => a.unit - b.unit)
    .slice(0, MAX_PARTS)
    .map((l) => ({
      label: `${l.number ?? "?"}${ZAI_UNITS[l.unit]}`,
      value: `${Math.round(l.percentage ?? 0)}%`,
      pct: l.percentage ?? 0,
    }))
}

async function fetchDeepseek() {
  const key = process.env.DEEPSEEK_API_KEY
  if (!key) return []
  const res = await fetch(DEEPSEEK_BALANCE, { headers: { Authorization: `Bearer ${key}` } })
  if (!res.ok) return []
  const info = (await res.json())?.balance_infos?.[0]
  if (!info) return []
  const total = Number(info.total_balance)
  // DeepSeek is pay-as-you-go, so what matters is money left rather than a
  // percentage; map it onto the same scale so one colour rule covers both
  const pct = total < BALANCE_LOW ? 100 : total < BALANCE_MEDIUM ? 60 : 0
  return [{ label: "bal", value: `${total.toFixed(2)} ${info.currency ?? ""}`.trim(), pct }]
}

function colorFor(theme, pct) {
  if (pct >= PCT_HIGH) return theme.error
  if (pct >= PCT_MEDIUM) return theme.warning
  return theme.success
}

/** current session id, or undefined outside a session route */
function sessionID(api) {
  const route = api.route.current
  return route?.name === "session" ? route.params?.sessionID : undefined
}

/** provider backing the current session, "" when unresolved */
function currentProvider(api) {
  try {
    const id = sessionID(api)
    if (!id) return ""
    const session = api.state.session.get(id)
    if (session?.model) return session.model.providerID
    const last = (api.state.session.messages(id) ?? []).filter((m) => m.role === "user").pop()
    return last?.model?.providerID ?? ""
  } catch {
    return ""
  }
}

/** the same "8.5K (1%)" opencode computes in component/prompt/index.tsx */
function contextUsage(api) {
  try {
    const id = sessionID(api)
    if (!id) return ""
    const messages = api.state.session.messages(id) ?? []
    const last = messages.findLast?.((m) => m.role === "assistant" && m.tokens?.output > 0)
    if (!last) return ""
    const t = last.tokens
    const total = t.input + t.output + t.reasoning + t.cache.read + t.cache.write
    if (total <= 0) return ""
    const model = api.state.provider?.find((p) => p.id === last.providerID)?.models?.[last.modelID]
    const limit = model?.limit?.context
    return limit ? `${formatNumber(total)} (${Math.round((total / limit) * 100)}%)` : formatNumber(total)
  } catch {
    return ""
  }
}

/**
 * Directory label: basename only, with the worktree name appended when the cwd
 * is inside a LINKED worktree - a linked worktree's git-dir differs from the
 * shared git-common-dir, while a main checkout has them equal. Same test as
 * claude/statusline.py. api.state.vcs only carries branch/default_branch and
 * path.worktree is the repo root either way, so this needs git itself.
 */
function directoryLabel(api) {
  const cwd = api.state.path?.directory || process.cwd()
  const name = basename(cwd)
  try {
    const git = (...args) =>
      execFileSync("git", ["-C", cwd, ...args], { encoding: "utf8", timeout: 1000, stdio: ["ignore", "pipe", "ignore"] }).trim()
    const gitDir = resolve(cwd, git("rev-parse", "--git-dir"))
    const commonDir = resolve(cwd, git("rev-parse", "--git-common-dir"))
    if (gitDir === commonDir) return { name, worktree: "" }
    return { name, worktree: basename(git("rev-parse", "--show-toplevel")) }
  } catch {
    return { name, worktree: "" }
  }
}

function StatusLine(props) {
  const line = createElement("text")
  setProp(line, "wrapMode", "none")

  const span = () => {
    const el = createElement("span")
    insertNode(line, el)
    return el
  }

  const dir = span()
  const worktree = span()
  const contextSep = span()
  const context = span()
  insert(dir, () => props.dir().name)
  insert(worktree, () => (props.dir().worktree ? ` ⎇ ${props.dir().worktree}` : ""))
  insert(contextSep, () => (props.context() ? " | " : ""))
  insert(context, () => props.context())

  // fixed nodes, blanked when a provider reports fewer windows than the last
  const parts = Array.from({ length: MAX_PARTS }, () => ({ sep: span(), label: span(), value: span() }))
  parts.forEach((p, i) => {
    insert(p.sep, () => (props.parts()[i] ? " | " : ""))
    insert(p.label, () => (props.parts()[i] ? `${props.parts()[i].label}: ` : ""))
    insert(p.value, () => props.parts()[i]?.value ?? "")
  })

  effect(() => {
    const theme = props.theme()
    setProp(dir, "style", { fg: theme.text })
    setProp(worktree, "style", { fg: theme.accent })
    setProp(contextSep, "style", { fg: theme.textMuted })
    setProp(context, "style", { fg: theme.textMuted })
    parts.forEach((p, i) => {
      const part = props.parts()[i]
      setProp(p.sep, "style", { fg: theme.textMuted })
      setProp(p.label, "style", { fg: theme.textMuted })
      setProp(p.value, "style", { fg: part ? colorFor(theme, part.pct) : theme.textMuted })
    })
  })

  return line
}

/**
 * Clips the bottom row off opencode's prompt - the one carrying the cwd, the
 * context indicator and the "tab agents" / "ctrl+p commands" hints. That row is
 * hardcoded in component/prompt/index.tsx with no slot of its own, so the only
 * lever is geometric: overflow "hidden" compiles to a real scissor rect in
 * OpenTUI's render pipeline, and a negative bottom margin pulls the last row
 * outside it. The margin is used rather than a fixed height so the wrapper keeps
 * sizing itself to the prompt's live height as the textarea grows.
 */
function ClippedPrompt(props) {
  const wrapper = createElement("box")
  setProp(wrapper, "width", "100%")
  setProp(wrapper, "overflow", "hidden")

  const inner = createElement("box")
  setProp(inner, "width", "100%")
  setProp(inner, "marginBottom", -1)
  insertNode(wrapper, inner)
  insert(inner, () => props.prompt())

  return wrapper
}

const tui = async (api) => {
  const [parts, setParts] = createSignal([])
  const [dir, setDir] = createSignal({ name: "", worktree: "" })

  const refresh = async () => {
    // git runs here rather than in render, so no subprocess on the draw path
    setDir(directoryLabel(api))
    const provider = currentProvider(api)
    try {
      // only the provider driving this session: ocz should not carry a
      // DeepSeek balance, and ocds should not carry z.ai windows
      if (provider.startsWith("zai")) setParts(await fetchZai())
      else if (provider === "deepseek") setParts(await fetchDeepseek())
      else setParts([])
    } catch {
      // keep the last good reading rather than flashing an error
    }
  }

  refresh()
  const timer = setInterval(refresh, REFRESH_MS)
  onCleanup(() => clearInterval(timer))

  // *_prompt_right is passed as the Prompt's `right` prop, so this renders
  // inline on the model row where the provider label used to sit
  const render = (ctx) =>
    createComponent(StatusLine, { theme: () => ctx.theme.current, parts, dir, context: () => contextUsage(api) })
  // replace mode: registering here drops the host's own <Prompt> fallback, so
  // we rebuild it through api.ui.Prompt. `right` must be re-threaded by hand or
  // the status line above disappears with it
  const promptSlot = (_ctx, props) => {
    const id = props?.session_id
    return createComponent(ClippedPrompt, {
      prompt: () =>
        api.ui.Prompt({
          sessionID: id,
          visible: props?.visible,
          disabled: props?.disabled,
          onSubmit: props?.on_submit,
          ref: props?.ref,
          right: id
            ? api.ui.Slot({ name: "session_prompt_right", session_id: id })
            : api.ui.Slot({ name: "home_prompt_right" }),
        }),
    })
  }

  api.slots.register({
    order: 100,
    slots: {
      session_prompt_right: render,
      home_prompt_right: render,
      session_prompt: promptSlot,
      home_prompt: promptSlot,
    },
  })
}

export default { id: "seroperson-quota-status", tui }
