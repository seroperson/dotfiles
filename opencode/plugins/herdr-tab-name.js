// Name the herdr pane after opencode's session title - herdr has no auto tab
// labels, so panes otherwise show up as "1", "2". One agent per tab claims
// the tab itself; when several agents share a tab the first one took the tab
// label, so later ones name only their own pane and every row in the agents
// sidebar stays distinct. Mirrors claude/hooks/herdr-tab-name.sh.

import { execFile } from "node:child_process"

const tabID = process.env.HERDR_TAB_ID
const paneID = process.env.HERDR_PANE_ID
let last = ""

const rename = (args) => execFile("herdr", args, () => {})

export const HerdrTabNamePlugin = async () => ({
  event: async ({ event }) => {
    if (!paneID || event?.type !== "session.updated") return
    const info = event.properties?.info
    // subagent sessions carry a parentID and title themselves separately
    if (!info?.title || info.parentID || info.title === last) return
    last = info.title
    if (!tabID) {
      rename(["pane", "rename", paneID, info.title])
      return
    }
    execFile("herdr", ["tab", "get", tabID], (_error, stdout) => {
      let tab
      try {
        tab = JSON.parse(stdout)?.result?.tab
      } catch {
        return
      }
      // a fresh tab's default label is its ordinal in the workspace ("3"),
      // not its public number - any purely numeric label is a default one
      const unclaimed = !tab?.label || /^[0-9]+$/.test(tab.label)
      rename(unclaimed ? ["tab", "rename", tabID, info.title] : ["pane", "rename", paneID, info.title])
    })
  },
})
