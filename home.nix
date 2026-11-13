{ config
, pkgs
, useSymlinks
, homeDirectory
, username
, dotfilesDirectory
, proxy
, onLinux
, onDarwin
, llmAgents
, herdrUpstream
, binaryPackages
, ...
}:
let
  inherit (import ./nix/utils.nix { inherit config useSymlinks dotfilesDirectory; sourceDirectory = ./.; })
    fileReference;

  # usagebar fork: upstream herdr-agent-usage plus a z.ai coding-plan
  # collector (herdr/patches/usagebar--zai-coding-plan.patch), so the Agent
  # Usage panel renders the credit-quota windows of z.ai plans (fetched with ZAI_API_KEY)
  # instead of a pay-as-you-go block. Pinned to the rev the installed plugin
  # tracks; bump rev + patch together when upstream moves
  usagebarFork = pkgs.buildGoModule {
    pname = "usagebar";
    version = "0.5.24+zai.2.codex.1.go.1";
    src = pkgs.fetchFromGitHub {
      owner = "senna-lang";
      repo = "herdr-agent-usage";
      rev = "v0.5.24";
      hash = "sha256-vlVYd7LnFIjekTjJp9I/4Inoo9Jxz4nlfJCN5+kDomU=";
    };
    patches = [
      ./herdr/patches/usagebar--zai-coding-plan.patch
      ./herdr/patches/usagebar--codex-app-server.patch
      ./herdr/patches/usagebar--opencode-go-api-key.patch
    ];
    vendorHash = "sha256-hbuaZ7QTyOb4OwBR9ZsSpzRLHGgC+0ooQ58Tc+bb62Y=";
    subPackages = [ "cmd/usagebar" ];
    env.CGO_ENABLED = "0";
  };

  videoModule = "${homeDirectory}/Development/pekingese/pekingese-showdown/video/nix/default.nix";

  # gpg-agent has no reliable PATH when launched on demand, so point it at the
  # pinentry store path directly (GUI prompt on darwin, terminal one on Linux)
  pinentryProgram =
    if pkgs.stdenv.isDarwin
    then "${pkgs.unstable.pinentry_mac}/bin/pinentry-mac"
    else "${pkgs.unstable.pinentry-curses}/bin/pinentry-curses";

in
{
  nixpkgs.config.allowUnfreePredicate = pkg:
    builtins.elem (pkgs.lib.getName pkg) [
      "claude-code"
      "claude"
    ];

  imports = [
    ./nix/backup.nix
    ./nix/maintenance.nix
    ./nix/guard.nix
    ./nix/hermes.nix
    ./nix/omp.nix
    ./nix/wsl.nix
  ]
  # private/ is a gitignored nested repo the flake copy never has, so --impure reads it in place
  ++ (
    let module = "${dotfilesDirectory}/private/default.nix"; in
    if builtins.pathExists module then [ module ] else [ ]
  )
  # the video toolkit (hyperframes, capcut, `claude --video`) lives in pekingese-showdown, read in place the same way
  ++ (if builtins.pathExists videoModule then [ videoModule ] else [ ]);

  warnings = pkgs.lib.optional (dotfilesDirectory != "" && !(builtins ? currentSystem))
    "pure evaluation skips private/ - pass --impure if it exists"
  ++ pkgs.lib.optional (pkgs.stdenv.isLinux && builtins ? currentSystem && !builtins.pathExists videoModule)
    "no video toolkit at ${videoModule} - claude --video and the video-* tools are gone";

  home = {
    inherit homeDirectory username;
    stateVersion = "25.11";
  };

  # The home.packages option allows you to install Nix packages into your
  # environment.
  home.packages = (with pkgs.unstable; [
    # Shell and tools
    zsh
    ripgrep # Searching file content
    jq # Json manipulation
    fd # Enhanced find
    fzf # Fuzzy finder (herdr command palette plugin)
    zoxide # Frecency-based directory jumper (bound to `j`)
    # on trial: deleting it and switching undoes it, zsh falls back to zaw's ^r
    atuin # Shell history search (bound to ^r); agent hooks record what agents run
    # agents log ~11k commands a day, their own db keeps ^r on yours instant
    (writeShellScriptBin "atuin-agents" ''ATUIN_CONFIG_DIR="$HOME/.config/atuin-agents" exec ${atuin}/bin/atuin "$@"'')
    bat # Enhanced cat
    eza # Enhanced ls
    delta # Enhanced git-diff
    jujutsu # Git-compatible DVCS that is both simple and powerful
    just # Enhanced make
    moor # Rust pager
    nix-search-cli # Use search.nixos.org directly from CLI
    pkgs.claude-code
    llmAgents.pi # Model-agnostic coding agent CLI (binary: pi)
    llmAgents.codex # OpenAI coding agent CLI
    llmAgents.opencode2 # OpenCode v2 CLI (binary: opencode2, wrapped as opencode below)
    # omp rides in through programs.omp below
    herdrUpstream
    binaryPackages.agf
    gh # GitHub client
    glab # GitLab client
    llmAgents.rtk # Improved CLI tools for LLMs (nixpkgs lags behind `rtk hook codex`)
    tree # `rtk tree` wraps it

    # using unwrapped nvim allows you to easily use it outside of NixOS
    neovim-unwrapped

    # nvim dependencies
    pkgs.curl
    pkgs.unzip
    pkgs.gzip
    pkgs.gcc
    pkgs.gnutar
    pkgs.gnumake
    tree-sitter # nvim-treesitter's main branch needs >= 0.26.1, the stable channel has 0.25

    # Java / Scala
    pkgs.jdk
    metals
    sbt
    mill

    # JS
    # v24; the only node on PATH since fnm was dropped - nothing here needs a
    # second version, and fnm's shell hook never ran in non-interactive shells,
    # so node silently differed depending on how a process was spawned
    nodejs
    bun
    pnpm
    openspec # spec-driven dev CLI

    # Python
    pkgs.uv

    # nix
    pkgs.nixd
    pkgs.deadnix
    pkgs.statix
  ]) ++ onLinux (with pkgs.unstable; [
    # wsl-open is WSL-only
    wsl-open
    # CDP browser for pi's Chrome DevTools MCP server; driven headless (no WSLg here)
    chromium
    # chromium headless finds zero system fonts on bare WSL, which renders
    # screenshot text as tofu; keep a base set in the profile
    dejavu_fonts
    noto-fonts
    noto-fonts-color-emoji
  ]) ++ onDarwin (with pkgs.unstable; [
    # Linux gets these from pacman, whose dirs come first in PATH
    git
    gnupg
    pinentry_mac
    python313
    gitlab-runner # `gitlab-runner register`; the launchd agent below runs it
  ]);

  # wire the profile fonts above into fontconfig so chromium (and fc-list) sees them
  fonts.fontconfig.enable = pkgs.stdenv.isLinux;

  home.sessionVariables = pkgs.lib.optionalAttrs proxy {
    # bun (pi) honors HTTP_PROXY, so loopback MCP servers need an explicit bypass
    NO_PROXY = "127.0.0.1,localhost,.svc.cluster.local";
    no_proxy = "127.0.0.1,localhost,.svc.cluster.local";
  };

  home.file.".zshenv" = {
    source = fileReference ./.zshenv;
  };

  # the nix node's global prefix is its own store path, so `npm install -g`
  # cannot write there. Point it at a writable dir instead - in .npmrc rather
  # than an env var because npm reads this whatever spawned it, while
  # hm-session-vars.sh is only sourced from .zshrc (interactive shells).
  # ${HOME} is expanded by npm itself, so this stays platform-neutral
  home.file.".npmrc".text = ''
    prefix=''${HOME}/.npm-global
  '';

  # Claude Code and pi both keep state next to their config, so only the config
  # files are linked here - credentials, history, projects and plugins stay
  # machine-local. Symlinked rather than generated so each agent can still write
  # back (Claude Code's /config, pi's /settings and `pi install`) into the repo.
  home.file.".claude/CLAUDE.md" = {
    source = fileReference ./claude/CLAUDE.md;
  };
  # reference-only: nothing loads this into context, CLAUDE.md just points at it
  home.file.".claude/RTK.md" = {
    source = fileReference ./claude/RTK.md;
  };
  home.file.".claude/settings.json" = {
    source = fileReference ./claude/settings.json;
  };
  home.file.".claude/keybindings.json" = {
    source = fileReference ./claude/keybindings.json;
  };
  # settings.json references these by path, so they have to travel with it
  home.file.".claude/hooks" = {
    source = fileReference ./claude/hooks;
    recursive = true;
  };
  home.file.".claude/agents" = {
    source = fileReference ./claude/agents;
  };
  # the god orchestrator; ~/.claude/skills itself stays machine-local, and pi
  # and omp read the same dir
  home.file.".claude/skills/god" = {
    source = fileReference ./claude/skills/god;
  };
  # through the linked skill dir, so the scripts find their sibling .md files
  # even when useSymlinks is off and fileReference copies single files. One
  # launcher, four names: the script reads its own basename to pick the agent
  home.file.".local/share/bin/claude-god" = {
    source = config.lib.file.mkOutOfStoreSymlink "${pkgs.lib.removeSuffix "/" homeDirectory}/.claude/skills/god/god";
  };
  home.file.".local/share/bin/pi-god" = {
    source = config.lib.file.mkOutOfStoreSymlink "${pkgs.lib.removeSuffix "/" homeDirectory}/.claude/skills/god/god";
  };
  home.file.".local/share/bin/omp-god" = {
    source = config.lib.file.mkOutOfStoreSymlink "${pkgs.lib.removeSuffix "/" homeDirectory}/.claude/skills/god/god";
  };
  home.file.".local/share/bin/codex-god" = {
    source = config.lib.file.mkOutOfStoreSymlink "${pkgs.lib.removeSuffix "/" homeDirectory}/.claude/skills/god/god";
  };
  home.file.".local/share/bin/herd" = {
    source = config.lib.file.mkOutOfStoreSymlink "${pkgs.lib.removeSuffix "/" homeDirectory}/.claude/skills/god/herd";
  };
  home.file.".claude/statusline.py" = {
    source = fileReference ./claude/statusline.py;
  };
  # Claude Code statusLine entry: tees the stdin payload into usagebar's
  # limits cache and toasts, then renders with statusline.py
  home.file.".claude/statusline-usagebar" = {
    source = fileReference ./claude/statusline-usagebar;
  };
  home.file.".claude/import-pi-session.py" = {
    source = fileReference ./claude/import-pi-session.py;
  };
  home.file.".claude/import-claude-codex.py" = {
    source = fileReference ./claude/import-claude-codex.py;
  };
  # replace-mode rewrites carry no visible header, so the rewrite prompt makes
  # the model emit one; see CLAUDISH_PROMPT_FILE in the wrapper below
  home.file.".claude/claudish-prompt.txt" = {
    source = fileReference ./claude/claudish-prompt.txt;
  };
  # herdr recovers claude outside an interactive shell, so the proxy auto-detect
  # from .zshrc never runs and API requests leave WSL unproxied (403). The
  # wrapper re-detects at spawn and execs the real binary; ~/.local/share/bin
  # sits ahead of ~/.nix-profile/bin in PATH (see .zshenv), so it wins. No
  # executable = true: that needs a build-time copy of an out-of-store source,
  # which the builder cannot see; the symlink carries the repo file's own mode
  home.file.".local/share/bin/claude" = {
    source = fileReference ./claude/claude;
  };
  home.file.".claude/codex.py" = {
    source = fileReference ./claude/codex.py;
  };
  home.file.".local/share/bin/cliproxyapi" = {
    source = "${pkgs.unstable.cliproxyapi}/bin/cliproxyapi";
  };

  # pi wraps like claude above, but to re-apply the local extension patches
  # (pi/patches) the moment its own update/install rewrites the tree, instead
  # of waiting for the next home-manager switch
  home.file.".local/share/bin/pi" = {
    source = fileReference ./pi/pi;
  };

  # Chrome DevTools MCP launches its browser through this wrapper: the
  # --executable-path in the machine-owned ~/.pi/agent/mcp.json points here.
  # Linux-only, like the chromium it wraps
  home.file.".local/share/bin/chromium-cdp" = pkgs.lib.mkIf pkgs.stdenv.isLinux {
    source = fileReference ./pi/chromium-cdp;
  };

  # see pi/fontconfig.conf header: without this file fontconfig finds no fonts.
  # Linux-only: darwin has a working default config this would shadow
  home.file.".config/fontconfig/fonts.conf" = pkgs.lib.mkIf pkgs.stdenv.isLinux {
    source = fileReference ./pi/fontconfig.conf;
  };

  # pi keeps its state in ~/.pi/agent, not XDG
  home.file.".pi/agent/settings.json" = {
    source = fileReference ./pi/settings.json;
  };

  # omp auto-discovers user extensions from its agent dir; same sources as pi,
  # loaded through omp's pi-compat layer where per-file failures are isolated,
  # so a pi-only extension degrades to a no-op instead of blocking startup
  home.file.".omp/agent/extensions" = {
    source = fileReference ./pi/extensions;
    recursive = true;
  };
  # an override: a same-id models entry replaces the bundled glm-5.3-flash and drops its effort map
  home.file.".pi/agent/models.json" = {
    source = fileReference ./pi/models.json;
  };
  # auto-discovered location, so /reload picks up edits without a restart
  home.file.".pi/agent/extensions" = {
    source = fileReference ./pi/extensions;
    recursive = true;
  };
  # pi-starship's footer config: the bundled catppuccin-powerline preset, seeded
  # here rather than picked through /starship so the choice is versioned
  home.file.".pi/agent/pi-starship.toml" = {
    source = fileReference ./pi/pi-starship.toml;
  };

  # pi's global instruction file is AGENTS.md; point it at the Claude Code one so
  # both agents read a single set of rules
  home.file.".pi/agent/AGENTS.md" = {
    source = fileReference ./claude/CLAUDE.md;
  };

  # pi manages its extension tree itself (settings.json npm:<pkg> entries,
  # materialized by `pi install`/`pi update`), so patched files there cannot be
  # home.file targets - an update would clobber them behind our back.
  # pi/patches holds the local fixes as <package>--<description>.patch files
  # and apply.sh re-applies them idempotently on every switch (non-fatally: a
  # drifted patch warns but must not block unrelated updates). The
  # .local/share/bin/pi wrapper below also re-applies right after `pi update` /
  # `pi install`, so a plain update never leaves the tree unpatched
  home.activation.applyPiPatches =
    config.lib.dag.entryAfter [ "linkGeneration" ]
      ''
        run ${pkgs.bash}/bin/bash ${./pi/patches/apply.sh} \
          "$HOME/.pi/agent/npm/node_modules" ${./pi/patches} ${pkgs.patch}/bin || true
      '';
  # pi installs with --legacy-peer-deps; peers from a plain npm run shadow the binary's embedded SDK
  home.file.".pi/agent/npm/.npmrc".text = ''
    legacy-peer-deps=true
  '';

  # zcode is the odd one out: no nix package fits. `zcode` in nixpkgs and in the
  # llm-agents flake is the Electron desktop app, and the terminal client is an
  # npm-only unofficial repack of the same runtime, so it is installed with
  # `npm install -g zcode-app-cli@latest` into ~/.npm-global (see .npmrc above).
  # Only its config is versioned here; sessions, credentials, the plugin store
  # and the skill/memory dirs stay machine-local under ~/.zcode.
  # force: unlike Claude Code and pi, zcode rewrites this file by replacing it
  # rather than writing through the symlink, so an in-app /model or /setup
  # detaches the link and the next switch would abort on a clobber check. The
  # repo file therefore wins on every activation - and that also keeps the
  # apiKey the setup wizard injects out of the repo
  home.file.".zcode/cli/config.json" = {
    source = fileReference ./zcode/config.json;
    force = true;
  };
  # zcode reads AGENTS.md only - never CLAUDE.md - so its user-scope
  # instructions point at the same file pi and Claude Code use
  home.file.".zcode/AGENTS.md" = {
    source = fileReference ./claude/CLAUDE.md;
  };
  # config.json references these by path, as claude/hooks does
  home.file.".zcode/hooks" = {
    source = fileReference ./zcode/hooks;
    recursive = true;
  };

  # codex keeps sessions, auth and its sqlite state in ~/.codex beside this, so
  # only the config is versioned. Symlinked, not generated: `codex mcp add` and
  # folder-trust writes go through the link into the repo, as Claude Code's do
  home.file.".codex/config.toml" = {
    source = fileReference ./codex/config.toml;
  };
  # opt-in chrome-devtools, selected with `codex --profile browser` - the same
  # per-launch gate as BROWSER_MCP=1 on pi and omp
  home.file.".codex/browser.config.toml" = {
    source = fileReference ./codex/browser.config.toml;
  };
  # rtk, dcg and the other shared guards live in the claude hooks dir; herdr
  # also writes its SessionStart hook here, through the link like config.toml
  home.file.".codex/hooks.json" = {
    source = fileReference ./codex/hooks.json;
  };
  home.file.".codex/AGENTS.md" = {
    source = fileReference ./claude/CLAUDE.md;
  };
  # codex has no config key for extra skill roots, so the whole directory is
  # linked rather than one entry per skill - that way hand-written skills placed
  # next to the upstream ones reach codex too, as they already do pi and omp
  home.file.".codex/skills".source =
    config.lib.file.mkOutOfStoreSymlink
      "${pkgs.lib.removeSuffix "/" homeDirectory}/.claude/skills";

  home.file.".local/share/bin/codex" = {
    source = fileReference ./codex/codex;
  };

  # herdr resumes and restarts OpenCode panes as `opencode`, while the v2
  # package names its binary opencode2; the wrapper also pins the TUI keys
  # and hides Zen's paid catalog
  home.file.".local/share/bin/opencode" = {
    source = fileReference ./opencode/opencode;
  };

  home.file.".local/share/bin/proxy-connect" = pkgs.lib.mkIf proxy {
    source = fileReference ./proxy/proxy-connect;
  };

  xdg.mime.enable = false;
  xdg.configFile = {
    # GNUPGHOME is set to ~/.config/gnupg in .zshenv, so gpg reads its config
    # (and keeps keys/sockets) here instead of ~/.gnupg. Generated rather than
    # symlinked from a file so the pinentry store path can be interpolated.
    "gnupg/gpg-agent.conf".text = ''
      # Remember an entered passphrase for 7 days (604800s). default = idle TTL,
      # max = hard cap; the *-ssh pair covers the agent's ssh-key cache.
      default-cache-ttl 604800
      max-cache-ttl 604800
      default-cache-ttl-ssh 604800
      max-cache-ttl-ssh 604800
      pinentry-program ${pinentryProgram}
    '';
    # keeps sbt state in ~/.cache, which the backup skips; the launcher reads
    # this file verbatim, so paths cannot use $HOME
    "sbt/sbtopts".text = ''
      -Dsbt.global.base=${pkgs.lib.removeSuffix "/" homeDirectory}/.cache/sbt
      -Dsbt.boot.directory=${pkgs.lib.removeSuffix "/" homeDirectory}/.cache/sbt/boot
      -Dsbt.ivy.home=${pkgs.lib.removeSuffix "/" homeDirectory}/.cache/ivy2
    '';
    "git" = {
      source = fileReference ./git;
      recursive = true;
    };
    "jj" = {
      source = fileReference ./jj;
      recursive = true;
    };
    "ideavim" = {
      source = fileReference ./ideavim;
      recursive = true;
    };
    "zsh" = {
      source = fileReference ./zsh;
      recursive = true;
    };
    # kept out of the zsh dir so its presence is what turns the proxy on
    "proxy/proxy.zsh" = pkgs.lib.mkIf proxy {
      source = fileReference ./proxy/proxy.zsh;
    };
    "nvim" = {
      source = fileReference ./astronvim;
      recursive = true;
    };
    "gh/config.yml" = {
      source = fileReference ./gh/config.yml;
    };
    "atuin/config.toml" = {
      source = fileReference ./atuin/config.toml;
    };
    "atuin-agents/config.toml" = {
      source = fileReference ./atuin/agents/config.toml;
    };
    # single files, not the whole dir: OpenCode keeps cli.json and herdr's
    # integration files beside them
    "opencode/opencode.jsonc" = {
      source = fileReference ./opencode/opencode.jsonc;
    };
    # OpenCode v2 reads AGENTS.md only; ~/.claude/skills it finds on its own
    "opencode/AGENTS.md" = {
      source = fileReference ./claude/CLAUDE.md;
    };
    # discovered plugin dirs, one link each because herdr writes into plugins/ too
    "opencode/plugins/hooks" = {
      source = fileReference ./opencode/plugins/hooks;
    };
    "opencode/plugins/zai-usage" = {
      source = fileReference ./opencode/plugins/zai-usage;
    };
    # single file, not the whole dir: herdr keeps its socket in ~/.config/herdr
    "herdr/config.toml" = {
      source = fileReference ./herdr/config.toml;
    };
    # herdr's omp agent-state integration, vendored from the herdr binary for
    # nix/omp.nix to load as an explicit omp extension
    "herdr/omp-agent-state.ts" = {
      source = fileReference ./herdr/omp-agent-state.ts;
    };
    # prefix+z launcher, bound under [[keys.command]] in herdr/config.toml
    "herdr/new-zcode-tab.sh" = {
      source = fileReference ./herdr/new-zcode-tab.sh;
    };
    # local plugin (prefix+m, sidebar color dots), registered by linkHerdrAgentMark
    "herdr/agent-mark" = {
      source = fileReference ./herdr/agent-mark;
      recursive = true;
    };
    # local usagebar fork (see usagebarFork above): manifest + wrapper scripts,
    # registered by linkHerdrUsagebar; bin/usagebar is the nix-built binary
    # linked by the same activation, so no gitignored artifact lives here
    "herdr/usagebar/herdr-plugin.toml" = {
      source = fileReference ./herdr/usagebar/herdr-plugin.toml;
    };
    "herdr/usagebar/bin/open-limits-pane.sh" = {
      source = fileReference ./herdr/usagebar/bin/open-limits-pane.sh;
    };
    "herdr/usagebar/bin/run-limits-pane.sh" = {
      source = fileReference ./herdr/usagebar/bin/run-limits-pane.sh;
    };
    "herdr/usagebar/bin/run-notify.sh" = {
      source = fileReference ./herdr/usagebar/bin/run-notify.sh;
    };
    "herdr/usagebar/bin/run-setup.sh" = {
      source = fileReference ./herdr/usagebar/bin/run-setup.sh;
    };
    "herdr/usagebar/bin/run-status.sh" = {
      source = fileReference ./herdr/usagebar/bin/run-status.sh;
    };
    "herdr/usagebar/bin/run-statusline.sh" = {
      source = fileReference ./herdr/usagebar/bin/run-statusline.sh;
    };
    "herdr/usagebar/bin/run-update-check.sh" = {
      source = fileReference ./herdr/usagebar/bin/run-update-check.sh;
    };
    "herdr/usagebar/bin/run-usagebar.sh" = {
      source = fileReference ./herdr/usagebar/bin/run-usagebar.sh;
    };
  };

  # the link canonicalizes to the repo checkout, so it survives rebuilds
  home.activation.linkHerdrAgentMark =
    config.lib.dag.entryAfter [ "linkGeneration" ]
      ''
        run ${herdrUpstream}/bin/herdr plugin link "$HOME/.config/herdr/agent-mark" > /dev/null || true
      '';

  # point the forked plugin's bin/usagebar at the nix build and (re)register
  # it, so a plugin uninstall or a fresh machine lands back on the fork
  home.activation.linkHerdrUsagebar =
    config.lib.dag.entryAfter [ "linkGeneration" ]
      ''
        ln -sfn ${usagebarFork}/bin/usagebar "$HOME/.config/herdr/usagebar/bin/usagebar"
        run ${herdrUpstream}/bin/herdr plugin link "$HOME/.config/herdr/usagebar" > /dev/null || true
      '';

  nix = {
    enable = true;
    package = pkgs.nix;
    settings = {
      connect-timeout = 5;
      download-attempts = 3;
      fallback = true;
    };
    # machine-local file holding `access-tokens = github.com=...` so
    # flake fetches authenticate (5000/hr vs 60/hr unauthenticated)
    # populated by the `nix-refresh-token` zsh helper; the activation
    # script below ensures it always exists so `!include` never errors
    extraOptions = ''
      !include ${pkgs.lib.removeSuffix "/" homeDirectory}/.config/nix/extra.conf
    '';
  };

  home.activation.ensureNixExtraConf = config.lib.dag.entryAfter [ "writeBoundary" ] ''
    run mkdir -p ${pkgs.lib.removeSuffix "/" homeDirectory}/.config/nix
    run touch ${pkgs.lib.removeSuffix "/" homeDirectory}/.config/nix/extra.conf
  '';

  # gpg refuses a homedir that isn't 0700; home-manager creates ~/.config/gnupg
  # at 0755 when linking gpg-agent.conf, so tighten it to silence the warning.
  home.activation.gnupgPermissions = config.lib.dag.entryAfter [ "writeBoundary" ] ''
    run mkdir -p ${pkgs.lib.removeSuffix "/" homeDirectory}/.config/gnupg
    run chmod 700 ${pkgs.lib.removeSuffix "/" homeDirectory}/.config/gnupg
  '';

  # GitLab CI runner as a darwin launchd agent. Registered out-of-band via
  # `gitlab-runner register` (writes the auth token to config.toml, untracked);
  # this just keeps it running.
  launchd.agents = pkgs.lib.optionalAttrs pkgs.stdenv.isDarwin (
    let
      home = pkgs.lib.removeSuffix "/" homeDirectory;
    in
    {
      gitlab-runner = {
        enable = true;
        config = {
          ProgramArguments = [
            "${pkgs.unstable.gitlab-runner}/bin/gitlab-runner"
            "run"
            "--working-directory"
            "${home}/.gitlab-runner"
            "--config"
            "${home}/.gitlab-runner/config.toml"
          ];
          RunAtLoad = true;
          KeepAlive = true;
          EnvironmentVariables = {
            # Docker Desktop's socket, not the default /var/run/docker.sock
            DOCKER_HOST = "unix://${home}/.docker/run/docker.sock";
            PATH = "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin";
          };
          StandardOutPath = "${home}/.gitlab-runner/runner.log";
          StandardErrorPath = "${home}/.gitlab-runner/runner.log";
        };
      };
    }
  );

  # a fixed socket the hermes gateway can share, unlike the zsh plugin's random one
  services.ssh-agent.enable = pkgs.stdenv.isLinux;

  # the MCP server behind the browser annotations had no supervisor, so it died
  # with whatever shell happened to start it
  systemd.user.services = pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
    vibe-annotations = {
      Unit = {
        Description = "Vibe Annotations server (browser annotations to MCP)";
        After = [ "network.target" ];
      };
      Service = {
        # not Type=forking: the npx wrapper stays in the foreground supervising
        # its child, so there is no fork-and-exit for systemd to wait on
        # npx spawns `sh`, which the profile stopped providing with busybox
        Environment = [ "PATH=${config.home.profileDirectory}/bin:${pkgs.bash}/bin" ];
        ExecStart = "${config.home.profileDirectory}/bin/npx -y vibe-annotations-server start";
        ExecStop = "${config.home.profileDirectory}/bin/npx -y vibe-annotations-server stop";
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = [ "default.target" ];
    };
    herdr-resume-watcher = {
      Unit.Description = "Map Codex panes to their locally owned sessions";
      Service = {
        Environment = [ "PATH=${config.home.profileDirectory}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:${pkgs.gnused}/bin:${pkgs.findutils}/bin:${pkgs.python3}/bin" ];
        ExecStart = let
          # a python scan every 5s with no codex running was the watcher's whole idle cost
          watcher = pkgs.writeShellScript "herdr-resume-watcher-loop" ''
            while true; do
              # builtin reads of every comm, since pgrep alone cost 20ms of CPU per tick
              for comm in /proc/[0-9]*/comm; do
                if { IFS= read -r name <"$comm"; } 2>/dev/null && [ "$name" = codex ]; then
                  ${pkgs.bash}/bin/bash ${pkgs.lib.removeSuffix "/" homeDirectory}/.claude/hooks/herdr-resume-watcher.sh || true
                  break
                fi
              done
              ${pkgs.coreutils}/bin/sleep 5
            done
          '';
        in "${watcher}";
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };

  # Let Home Manager install and manage itself.
  programs.home-manager.enable = true;
}
