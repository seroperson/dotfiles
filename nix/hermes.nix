{ config, lib, pkgs, useSymlinks, dotfilesDirectory, hermesAgent, llmAgents, xmcpSrc, threadsMcpSrc, ... }:
let
  inherit (import ./utils.nix { inherit config useSymlinks dotfilesDirectory; sourceDirectory = ../.; })
    fileReference;

  hermesHome = "${lib.removeSuffix "/" config.home.homeDirectory}/.hermes";
  hermesPackage = llmAgents.hermes-agent // {
    # The upstream module needs this interpreter only to read the package's schema version
    hermesVenv = pkgs.writeShellScriptBin "python3" ''
      PYTHONPATH=${llmAgents.hermes-agent.src} exec ${llmAgents.hermes-agent.pmRuntime}/bin/python3 "$@"
    '';
  };
  # absolute, because the shell-hook consent entries below must match verbatim
  dcgHook = "${hermesHome}/agent-hooks/dcg-guard.sh";
  tabNameHook = "${hermesHome}/agent-hooks/herdr-tab-name.sh";

  # untracked (machine-based.* in .gitignore): ZAI_API_KEY, TELEGRAM_BOT_TOKEN
  # and TELEGRAM_ALLOWED_USERS. The gateway service only exists once it does
  gatewayEnv = "${dotfilesDirectory}/hermes/machine-based.env";
  gatewayReady = dotfilesDirectory != "" && builtins.pathExists gatewayEnv;

  # untracked too: the X app's OAuth 1.0a keys and @seroperson's access token.
  # Not in gatewayEnv, as ~/.hermes/.env keys reach the terminal tool's `env`
  xmcpEnv = "${dotfilesDirectory}/hermes/machine-based.xmcp.env";
  xmcpReady = dotfilesDirectory != "" && builtins.pathExists xmcpEnv;
  # patched to stdio (no localhost port anyone could post through) and to a
  # pre-issued token instead of a browser login on every start
  xmcpServer = pkgs.applyPatches { name = "xmcp"; src = xmcpSrc; patches = [ ./xmcp.patch ]; };
  xmcpPython = pkgs.python3.withPackages (ps: [ ps.fastmcp ps.httpx ps.requests ps.requests-oauthlib ]);
  xmcp = pkgs.writeShellScript "xmcp" ''
    set -a
    . ${xmcpEnv}
    set +a
    exec ${xmcpPython}/bin/python ${xmcpServer}/server.py
  '';

  # untracked too: THREADS_ACCESS_TOKEN and the optional app id/secret from a
  # Meta app with the Threads use case
  threadsEnv = "${dotfilesDirectory}/hermes/machine-based.threads.env";
  threadsReady = dotfilesDirectory != "" && builtins.pathExists threadsEnv;
  # upstream ships no lockfile and never compiled: the pins in
  # threads-mcp-package.json make it boot (zod 4) and the package.json bin path
  # point at the dist file tsc actually emits; tsc still exits nonzero on three
  # type-only errors (undici vs @types/node fetch identities), so the build
  # ignores its exit code and asserts the emitted entry instead
  threadsMcpServer = pkgs.buildNpmPackage {
    pname = "threads-mcp";
    version = "0.0.0-unstable-2026-05-04";
    src = threadsMcpSrc;
    npmDepsHash = "sha256-68Dg6NtDUjs0aw+SRx+2JQspDjSwnh6iMssE+sU8pYQ=";
    dontNpmBuild = true;
    buildPhase = ''
      runHook preBuild
      npm run build || true
      test -f dist/src/index.js
      runHook postBuild
    '';
    postPatch = ''
      cp ${../hermes/threads-mcp-package.json} package.json
      cp ${../hermes/threads-mcp-package-lock.json} package-lock.json
    '';
  };
  threadsMcp = pkgs.writeShellScript "threads-mcp" ''
    set -a
    . ${threadsEnv}
    set +a
    exec ${pkgs.nodejs}/bin/node ${threadsMcpServer}/lib/node_modules/threads-mcp/dist/src/index.js
  '';
in
{
  imports = [ hermesAgent.homeManagerModules.default ];

  # Linux only: the darwin box sits behind a proxy the launcher does not detect
  config = lib.mkIf pkgs.stdenv.isLinux {
    programs.hermes-agent.enable = true;

    # switch merges `settings` into ~/.hermes/config.yaml. The CLI takes the key
    # from the shell's ZAI_API_KEY; the gateway from gatewayEnv, copied into
    # ~/.hermes/.env since a systemd unit never sources machine-based.zshenv
    services.hermes-agent = {
      enable = true;
      package = hermesPackage;
      # the module's default keeps homeDirectory's trailing slash: /home/<user>//.hermes
      inherit hermesHome;

      # unpinned, zai probes the pay-per-token endpoint ahead of the coding plan
      environment.GLM_BASE_URL = "https://api.z.ai/api/coding/paas/v4";

      # off by choice, the idle gateway held ~1% of a core; gatewayReady is all it needs to come back
      gateway.enable = false;
      environmentFiles = lib.optional gatewayReady gatewayEnv;

      # the gateway unit's PATH is hermes, bash, coreutils and git only; the
      # cluster workflow in pekingese-showdown's INFRA.md is ssh-to-node plus
      # kubectl there, with jq to parse what comes back - no sops (an agent
      # never decrypts secrets) and no flux (INFRA.md drives it via kubectl)
      # unstable channel, matching the same tools in home.packages: two
      # versions of one binary collide in home-manager-path
      extraPackages = [
        pkgs.unstable.kubectl
        pkgs.unstable.openssh
        pkgs.unstable.jq
      ];

      mcpServers = lib.mkIf (xmcpReady || threadsReady) {
        x = lib.mkIf xmcpReady {
          command = "${xmcp}";
          env = {
            # write-only: read tools would feed strangers' posts to an agent holding a shell and secrets
            X_API_TOOL_ALLOWLIST = "createPosts,getUsersMe";
            # its INFO logging prints the access token into hermes' MCP log
            X_API_DEBUG = "0";
          };
        };
        threads = lib.mkIf threadsReady {
          command = "${threadsMcp}";
          # write-only like the x server above: publishing plus identity and
          # quota, which carry no third-party content; delete_thread excluded
          # so a misfire can never retract what is already public
          tools.include = [
            "create_thread_container"
            "publish_thread"
            "create_and_publish_thread"
            "repost_thread"
            "get_me"
            "get_publishing_limit"
          ];
        };
      };

      # reinstalled on every switch, so only these hooks keep their consent
      hermesHomeFiles."shell-hooks-allowlist.json" = builtins.toJSON {
        approvals = [
          { event = "pre_tool_call"; command = dcgHook; }
          { event = "pre_llm_call"; command = tabNameHook; }
        ];
      };

      settings = {
        model = {
          provider = "zai";
          default = "glm-5.3-flash";
          # not in hermes' catalog yet, so the window cannot be auto-detected
          context_length = 1000000;
        };
        # below pi's "high": on Telegram that thinking was ~40% of each reply's wall time
        agent.reasoning_effort = "medium";
        # off the main model it replays a compact digest, not the whole chat, and honours this effort
        auxiliary.background_review = {
          provider = "zai";
          model = "glm-4.7";
          reasoning_effort = "low";
        };
        # Telegram DMs show the reply as it is written instead of only when the turn ends
        streaming.enabled = true;

        # the module defaults this to $HOME; "." keeps the CLI in the launch dir
        terminal.cwd = ".";

        skills.external_dirs = [
          "~/.claude/skills"
          # project skills load only from external dirs, and the gateway never runs in the repo
          "~/Development/pekingese/pekingese-showdown/.agents/skills"
        ];

        # no prompts, like the other agents here: dcg guards shell calls, and
        # deny globs still apply with approvals off
        approvals = {
          mode = "off";
          deny = [
            "*git push*"
            "*gh pr create*"
            "*gh pr comment*"
            "*gh pr review*"
            "*gh pr merge*"
            "*gh pr close*"
            "*gh pr edit*"
            "*gh issue create*"
            "*gh issue comment*"
            "*gh issue close*"
            "*gh issue edit*"
            "*gh release create*"
            "*gh repo create*"
            "*gh repo delete*"
            "*gh api*--method*"
            "*gh api* -x *"
          ];
        };
        # herdr's own integration (`herdr integration install hermes` output),
        # linked from the repo rather than installed, so its enable flag lives here
        plugins.enabled = [ "herdr-agent-state" ];
        hooks = {
          pre_tool_call = [{
            matcher = "terminal";
            command = dcgHook;
            timeout = 10;
            fail_closed = true;
          }];
          pre_llm_call = [{
            command = tabNameHook;
            timeout = 5;
          }];
        };

        # it would otherwise borrow and rotate the Claude Code login
        auth.adopt_external_logins = false;
        # the venv is sealed in the store; no PyPI installs behind nix's back
        security.allow_lazy_installs = false;
        telemetry.shared_metrics = {
          enabled = false;
          send = false;
        };
      };
    };

    systemd.user.services.hermes-agent = lib.mkIf config.services.hermes-agent.gateway.enable {
      Service = {
        # a user unit gets it via a userns that shows root's files as nobody's, which ssh refuses
        PrivateTmp = lib.mkForce false;
        # services.ssh-agent's socket (home.nix), shared with the shells
        Environment = [ "SSH_AUTH_SOCK=%t/ssh-agent" ];
      };
    };

    # ~/.local/share/bin sits ahead of ~/.nix-profile/bin in PATH (see .zshenv)
    home.file.".local/share/bin/hermes" = {
      source = fileReference ../hermes/hermes;
    };
    home.file.".hermes/agent-hooks/dcg-guard.sh" = {
      source = fileReference ../hermes/agent-hooks/dcg-guard.sh;
    };
    home.file.".hermes/agent-hooks/herdr-tab-name.sh" = {
      source = fileReference ../hermes/agent-hooks/herdr-tab-name.sh;
    };
    home.file.".hermes/plugins/herdr-agent-state" = {
      source = fileReference ../hermes/plugins/herdr-agent-state;
      recursive = true;
    };
    # no global AGENTS.md slot in hermes, so the shared rules follow its default persona
    home.file.".hermes/SOUL.md".text =
      builtins.readFile "${hermesAgent}/SOUL.md" + "\n\n" + builtins.readFile ../claude/CLAUDE.md
      + "\n\n" + builtins.readFile ../hermes/projects.md;
  };
}
