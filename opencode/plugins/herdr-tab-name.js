// Name the herdr tab after opencode's session title - herdr has no auto tab
// labels, so panes otherwise show up as "1", "2". Mirrors
// claude/hooks/herdr-tab-name.sh, which does the same from a Stop hook.

import { execFile } from "node:child_process"

const tabID = process.env.HERDR_TAB_ID
let last = ""

export const HerdrTabNamePlugin = async () => ({
  event: async ({ event }) => {
    if (!tabID || event?.type !== "session.updated") return
    const info = event.properties?.info
    // subagent sessions carry a parentID and title themselves separately
    if (!info?.title || info.parentID || info.title === last) return
    last = info.title
    execFile("herdr", ["tab", "rename", tabID, info.title], () => {})
  },
})
