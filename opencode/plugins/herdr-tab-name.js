// Label the herdr sidebar row after opencode's session title, or the git
// worktree when opencode runs in one - reported as the pane title, which the
// sidebar's `pane` token shows. The first agent in a fresh tab also claims
// the tab label. Mirrors claude/hooks/herdr-tab-name.sh.

import { execFile, execFileSync } from "node:child_process"
import { basename } from "node:path"

const tabID = process.env.HERDR_TAB_ID
const paneID = process.env.HERDR_PANE_ID
let last = ""

const herdr = (args) => execFile("herdr", args, () => {})

const worktreeName = (cwd) => {
  try {
    const [dir, common, top] = execFileSync(
      "git",
      ["-C", cwd, "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir", "--show-toplevel"],
      { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], timeout: 2000 },
    ).split("\n")
    return top && dir !== common ? basename(top) : undefined
  } catch {
    // not a git checkout
    return undefined
  }
}

export const HerdrTabNamePlugin = async ({ directory }) => {
  const worktree = paneID ? worktreeName(directory) : undefined
  return {
    event: async ({ event }) => {
      if (!paneID || event?.type !== "session.updated") return
      const info = event.properties?.info
      // subagent sessions carry a parentID and title themselves separately
      if (!info?.title || info.parentID) return
      const label = worktree ?? info.title
      if (label === last) return
      last = label
      herdr(["pane", "report-metadata", paneID, "--source", "herdr-tab-name", "--agent", "opencode", "--title", label])
      if (!tabID) return
      execFile("herdr", ["tab", "get", tabID], (_error, stdout) => {
        let tab
        try {
          tab = JSON.parse(stdout)?.result?.tab
        } catch {
          return
        }
        // a fresh tab's default label is its ordinal in the workspace ("3"),
        // not its public number - any purely numeric label is a default one
        if (!tab?.label || /^[0-9]+$/.test(tab.label)) herdr(["tab", "rename", tabID, label])
      })
    },
  }
}
