{
  omp,
  binaryPackages,
  ...
}:
{
  imports = [ omp.homeManagerModules.default ];

  # omp rewrites config.yml at runtime (it takes a lock on the file), so the
  # upstream module installs a generated copy instead of a store symlink -
  # /settings edits made inside omp are lost on the next switch
  programs.omp = {
    enable = true;
    package = binaryPackages.omp;

    settings = {
      # foreign user-level roots are opt-in: this pulls ~/.claude/CLAUDE.md in
      # as the user context file plus Claude skills, hooks, MCP servers and
      # marketplace plugins, so the Claude side is wired without any duplication
      enabledProviders = [ "claude" ];

      # the claude discovery provider alone does not cover the shared skills
      # dir; this is omp's own switch for ~/.claude/skills
      skills.enableClaudeUser = true;

      # mirrors pi's settings.json: only the two coding-plan providers
      enabledModels = [
        "zai/*"
        "deepseek/*"
      ];

      # omp 18.12.6 crashes uncaught on stat ~/.aws/credentials when ~/.aws is
      # not a directory (this machine has a stray empty file there); gating the
      # two AWS model providers out skips their credential probe entirely
      disabledProviders = [
        "amazon-bedrock"
        "bedrock-mantle"
        "opencode-zen" # OPENCODE_API_KEY unlocks Zen's pay-per-use catalog too, only Go is subscribed
      ];

      # pi ran glm-5.3-flash at high thinking; the selector suffix pins the
      # level the role starts on
      modelRoles.default = "zai/glm-5.3-flash:high";
      defaultThinkingLevel = "high";

      # pi's retry block; pi's provider.timeoutMs has no omp equivalent
      retry = {
        maxRetries = 8;
        baseDelayMs = 5000;
        maxDelayMs = 120000;
      };

      astGrep.enabled = true;

      startup.quiet = true;
      symbolPreset = "nerd";

      # user picked titanium in omp's /settings; unknown names fall back to plain dark
      theme.dark = "titanium";
      theme.light = "light";
      composer.shape = "claude";
      setupVersion = 2;

      # generated and /rename titles otherwise get an `<icon> <CODE>:` card
      # prefix, which then rides into the herdr tab label as well
      title.icons = "boring";

      # ctrl+t persists the toggle into config.yml, which every switch regenerates
      hideThinkingBlock = true;

      # transcript shows only prose - model tool calls and results stay out of the dialogue
      display.hideToolActivity = true;

      # pi compacted the 1M-window coding models at 400k used (600k reserve);
      # fixed triggers hold that line for both providers against the 15%-of-
      # window default, while leaving any future small-window model alone
      compaction.modelThresholds = {
        "zai/*" = "f400000";
        "deepseek/*" = "f400000";
      };

      # `status` carries omp-location.ts: path only sees the session cwd, never the worktree the agent cds into
      # git stays out - the branch already lives in herdr's sidebar
      statusLine = {
        preset = "custom";
        separator = "powerline";
        leftSegments = [ "pi" "model" "status" ];
        rightSegments = [ "usage" "context_pct" "cost" ];
        # the status segment already renders extension statuses; without this
        # omp draws the same statuses a second time in its footer hook-status slot
        showHookStatus = false;
        segmentOptions = {
          model.showThinkingLevel = true;
        };
      };

      # omp discovers Claude skills and MCP servers itself; these two pi
      # extensions would load the same data a second time. zai-usage and
      # session-name paint pi-starship chips that omp's usage segment and its
      # band title already cover. herdr-tab-name stays on: it sniffs the agent
      # kind from the session store, so omp panes get their renames and worktree
      # labels reported under --agent omp
      disabledExtensions = [
        "extension-module:claude-skills"
        "extension-module:claude-mcp"
        "extension-module:zai-usage"
        "extension-module:session-name"
      ];

      # vendored from the herdr binary: `herdr integration install omp` writes
      # into the read-only shared extensions symlink, and pi loads that dir too
      extensions = [ "~/.config/herdr/omp-agent-state.ts" ];
    };
  };
}
