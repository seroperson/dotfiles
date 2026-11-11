import { Plugin } from "@opencode/plugin/tui"
import { createEffect, createSignal, For, on, Show } from "solid-js"

const ZAI_QUOTA = "https://api.z.ai/api/monitor/usage/quota/limit"
const DEEPSEEK_BALANCE = "https://api.deepseek.com/user/balance"
const TTL_MS = 60_000
// same windows and labels as pi/extensions/zai-usage.ts
const WINDOWS = [[3, "5h"], [6, "wk"]] as const
// same thresholds as claude/statusline.py, so every agent colours alike
const PCT_HIGH = 80
const PCT_MEDIUM = 50
const BALANCE_LOW = 5
const BALANCE_MEDIUM = 20

type Kind = "zai" | "deepseek" | ""
type Part = { label: string; value: string; pct: number }
type Limit = { unit: number; percentage?: number; usage?: number; remaining?: number }

function kindOf(providerID: string | undefined): Kind {
  if (providerID?.startsWith("zai")) return "zai"
  return providerID === "deepseek" ? "deepseek" : ""
}

function percent(limit: Limit) {
  if (typeof limit.percentage === "number") return Math.round(limit.percentage)
  const total = limit.usage ?? 0
  return total ? Math.round((100 * (total - (limit.remaining ?? 0))) / total) : 0
}

async function zai(): Promise<Part[]> {
  const key = process.env.ZAI_API_KEY
  if (!key) return []
  const response = await fetch(ZAI_QUOTA, { headers: { Authorization: `Bearer ${key}` } })
  if (!response.ok) throw new Error(`http ${response.status}`)
  const limits: Limit[] = (await response.json())?.data?.limits ?? []
  return WINDOWS.flatMap(([unit, label]) => {
    const limit = limits.find((entry) => entry.unit === unit)
    return limit ? [{ label, value: `${percent(limit)}%`, pct: percent(limit) }] : []
  })
}

async function deepseek(): Promise<Part[]> {
  const key = process.env.DEEPSEEK_API_KEY
  if (!key) return []
  const response = await fetch(DEEPSEEK_BALANCE, { headers: { Authorization: `Bearer ${key}` } })
  if (!response.ok) throw new Error(`http ${response.status}`)
  const info = (await response.json())?.balance_infos?.[0]
  if (!info) return []
  const total = Number(info.total_balance)
  // pay-as-you-go: money left maps onto the percent scale so one colour rule covers both
  const pct = total < BALANCE_LOW ? 100 : total < BALANCE_MEDIUM ? 60 : 0
  return [{ label: "bal", value: `${total.toFixed(2)} ${info.currency ?? ""}`.trim(), pct }]
}

function color(token: unknown) {
  return token && typeof token === "object" && "base" in token ? (token as { base: unknown }).base : token
}

export default Plugin.define({
  id: "seroperson.zai-usage",
  setup(context) {
    const cache = new Map<Kind, { at: number; parts: Part[] }>()
    const [reading, setReading] = createSignal<{ kind: Kind; parts: Part[] }>({ kind: "", parts: [] })
    let active: Kind = ""

    const refresh = async (kind: Kind, force = false) => {
      active = kind
      if (!kind) return
      const hit = cache.get(kind)
      if (hit && !force && Date.now() - hit.at < TTL_MS) return setReading({ kind, parts: hit.parts })
      try {
        const parts = kind === "zai" ? await zai() : await deepseek()
        cache.set(kind, { at: Date.now(), parts })
        if (active === kind) setReading({ kind, parts })
      } catch {
        // keep the last good reading rather than flashing an error on a blip
      }
    }

    const timer = setInterval(() => void refresh(active, true), TTL_MS)
    let stop = () => {}
    try {
      stop = context.data.on("session.execution.succeeded", () => void refresh(active, true))
    } catch {}

    const Status = () => {
      const kind = () => kindOf(context.ui.model.current()?.providerID)
      createEffect(on(kind, (next) => void refresh(next)))
      const parts = () => (reading().kind === kind() ? reading().parts : [])
      const tone = (pct: number) =>
        color(pct >= PCT_HIGH ? context.theme.text.feedback.error : pct >= PCT_MEDIUM ? context.theme.text.feedback.warning : context.theme.text.feedback.success)
      return (
        <Show when={parts().length > 0}>
          <box flexShrink={0}>
            <text wrapMode="none">
              <For each={parts()}>
                {(part, index) => (
                  <>
                    <span style={{ fg: color(context.theme.text.muted) }}>{`${index() ? " · " : ""}${part.label} `}</span>
                    <span style={{ fg: tone(part.pct) }}>{part.value}</span>
                  </>
                )}
              </For>
            </text>
          </box>
        </Show>
      )
    }

    const unslot = [
      context.ui.slot({ append: "prompt.footer.status", render: () => <Status /> }),
      context.ui.slot({ append: "home.footer.status", render: () => <Status /> }),
    ]
    return () => {
      clearInterval(timer)
      stop()
      for (const release of unslot) release()
    }
  },
})
