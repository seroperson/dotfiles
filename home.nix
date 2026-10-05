{ config
, pkgs
, useSymlinks
, homeDirectory
, username
, dotfilesDirectory
, multiplexer
, proxy
, onLinux
, onDarwin
, llmAgents
, herdrUpstream
, agfSrc
, ...
}:
let
  inherit (import ./nix/utils.nix { inherit config useSymlinks dotfilesDirectory; sourceDirectory = ./.; })
    fileReference;

  # gpg-agent has no reliable PATH when launched on demand, so point it at the
  # pinentry store path directly (GUI prompt on darwin, terminal one on Linux)
  pinentryProgram =
    if pkgs.stdenv.isDarwin
    then "${pkgs.unstable.pinentry_mac}/bin/pinentry-mac"
    else "${pkgs.unstable.pinentry-all}/bin/pinentry";

  # unified session picker for CC/pi/Codex/etc sessions; built from the pinned
  # source flake input, reusing its Cargo.lock so no hash pinning is needed
  agf = pkgs.unstable.rustPlatform.buildRustPackage {
    pname = "agf";
    version = "0.15.1";
    src = agfSrc;
    cargoLock.lockFile = "${agfSrc}/Cargo.lock";
    # its PTY tests drive the built binary through a python3 helper that screen-
    # scrapes the TUI with pyte
    nativeCheckInputs = [ (pkgs.unstable.python3.withPackages (ps: [ ps.pyte ])) ];
    # the replay suite asserts wcwidth is exactly 0.2.13; nixpkgs ships 0.8.2
    checkFlags = [ "--skip=terminal_screen_replays_diff_and_partial_frames" ];
  };
in
{
  nixpkgs.config.allowUnfreePredicate = pkg:
    builtins.elem (pkgs.lib.getName pkg) [
      "yandex-cloud"
      "claude-code"
      "claude"
    ];

  imports = [
    ./nix/tmux.nix
    ./nix/backup.nix
    ./nix/maintenance.nix
    ./nix/guard.nix
  ]
  # private/ is a gitignored nested repo the flake copy never has, so --impure reads it in place
  ++ (
    let module = "${dotfilesDirectory}/private/default.nix"; in
    if builtins.pathExists module then [ module ] else [ ]
  );

  warnings = pkgs.lib.optional (dotfilesDirectory != "" && !(builtins ? currentSystem))
    "pure evaluation skips private/ - pass --impure if it exists";

  home = {
    inherit homeDirectory username;
    stateVersion = "25.11";
  };

  # The home.packages option allows you to install Nix packages into your
  # environment.
  home.packages = (with pkgs.unstable; [
    # Shell and tools
    git
    zsh
    tmux
    tmuxinator
    ripgrep # Searching file content
    nix-index
    jq # Json manipulation
    yq # Yaml manipulation
    fd # Enhanced find
    fzf # Fuzzy finder (herdr command palette plugin)
    bat # Enhanced cat
    eza # Enhanced ls
    ouch # Universal archiver
    comma # Runs programs without installing them
    delta # Enhanced git-diff
    jujutsu # Git-compatible DVCS that is both simple and powerful
    dua # Disk usage
    htop # Enhanced top
    just # Enhanced make
    socat # For proxying SSH
    moor # Rust pager
    nix-search-cli # Use search.nixos.org directly from CLI
    grpcurl # curl for grpc
    pkgs.claude-code
    llmAgents.opencode # AI coding agent for the terminal
    llmAgents.pi # Model-agnostic coding agent CLI (binary: pi)
    # deliberately not llmAgents.codex, unlike the two above: it has no binary
    # cache reachable as a non-trusted user, so every bump is a long rust build
    # from source, while the nixpkgs one substitutes and tracks within days
    codex # OpenAI coding agent CLI
    herdrUpstream # Multiplexer/runtime hosting coding-agent terminals (herdr master via flake input)
    agf # AI agent session finder TUI (CC/pi/Codex/OpenCode/etc, via flake input)
    gh # GitHub client
    gnupg # GPG (pinentry installed per-platform below)
    gitlab-runner # GitLab CI runner (registered locally, runs via launchd)
    gdu # Disk Usage
    radare2
    llmAgents.rtk # Improved CLI tools for LLMs (nixpkgs lags behind `rtk hook codex`)
    tree # busybox's applet cannot parse the -I that `rtk tree` injects
    steamguard-cli # bayouledger tools

    # using unwrapped nvim allows you to easily use it outside of NixOS
    neovim-unwrapped

    # nvim dependencies
    pkgs.curl
    pkgs.unzip
    pkgs.gzip
    pkgs.gcc
    pkgs.gnutar
    pkgs.gnumake
    pkgs.tree-sitter

    # yandex-cloud

    # Java / Scala
    pkgs.jdk
    pkgs.coursier
    metals
    pkgs.bloop
    sbt
    pkgs.scala-cli
    pkgs.scalafix
    pkgs.scalafmt
    mill
    gradle_9
    maven
    jdt-language-server

    # JS
    # v24; the only node on PATH since fnm was dropped - nothing here needs a
    # second version, and fnm's shell hook never ran in non-interactive shells,
    # so node silently differed depending on how a process was spawned
    nodejs
    yarn
    bun
    pnpm
    openspec # spec-driven dev CLI

    # Go
    go
    golangci-lint
    gofumpt
    go-task

    # Rust
    rustup

    # .NET
    dotnet-sdk_10

    # Ruby
    rbenv
    rubocop
    libyaml

    # Python
    pkgs.uv
    python313
    # (pkgs.callPackage (import ./nix/python.nix) { })

    # nix
    pkgs.nixd
    pkgs.alejandra
    pkgs.deadnix
    pkgs.statix
  ]) ++ onLinux (with pkgs.unstable; [
    # busybox has no darwin platform support; wsl-open is WSL-only
    busybox
    wsl-open
    awscli2
    # Linux-only: helm 4.2.0's darwin build is broken and uncached
    kubernetes-helm
    pinentry-all
    # CDP browser for pi-chrome-devtools; driven headless (no WSLg here)
    chromium
    # chromium headless finds zero system fonts on bare WSL, which renders
    # screenshot text as tofu; keep a base set in the profile
    dejavu_fonts
    noto-fonts
    noto-fonts-color-emoji
  ]) ++ onDarwin (with pkgs.unstable; [
    pinentry_mac
  ]);

  # wire the profile fonts above into fontconfig so chromium (and fc-list) sees them
  fonts.fontconfig.enable = pkgs.stdenv.isLinux;

  # selects which multiplexer zsh autostarts (zsh/soft/multiplexer.zsh)
  home.sessionVariables = {
    TERMINAL_MULTIPLEXER = multiplexer;
  } // pkgs.lib.optionalAttrs proxy {
    # bun (pi) honors HTTP_PROXY, so loopback MCP servers need an explicit bypass
    NO_PROXY = "127.0.0.1,localhost,.svc.cluster.local";
    no_proxy = "127.0.0.1,localhost,.svc.cluster.local";
  } // (
    # LD_LIBRARY_PATH is a no-op on macOS (the dyld loader ignores it), so these
    # native-linking hints only make sense on Linux
    pkgs.lib.optionalAttrs pkgs.stdenv.isLinux (with pkgs; {
      LD_LIBRARY_PATH = lib.concatStringsSep ":" [
        (lib.makeLibraryPath [
          libclang
          glib
          libyaml.out
        ])
        "$HOME/.nix-profile/lib"
        "$LD_LIBRARY_PATH"
      ];
      CPATH = lib.makeSearchPath "include" [ libyaml.dev ];
      LIBRARY_PATH = lib.makeLibraryPath [ libyaml.out ];
    })
  );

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

  # GRADLE_USER_HOME is ~/.cache/gradle (.zshenv), which the backup skips, so
  # the one hand-written file there is regenerated by every switch
  home.file.".cache/gradle/gradle.properties".text = pkgs.lib.optionalString proxy ''
    systemProp.http.proxyHost=192.168.50.112
    systemProp.http.proxyPort=10808
    systemProp.https.proxyHost=192.168.50.112
    systemProp.https.proxyPort=10808
    systemProp.http.nonProxyHosts=localhost|127.0.0.1
  '' + ''
    org.gradle.java.installations.paths=${pkgs.jdk17}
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
  home.file.".claude/statusline.py" = {
    source = fileReference ./claude/statusline.py;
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

  # pi wraps like claude above, but to re-apply the local extension patches
  # (pi/patches) the moment its own update/install rewrites the tree, instead
  # of waiting for the next home-manager switch
  home.file.".local/share/bin/pi" = {
    source = fileReference ./pi/pi;
  };

  # pi-chrome-devtools launches its managed browser headed and has no headless
  # option; this WSL2 box has no display, so browser.executablePath in the
  # machine-owned ~/.pi/agent/pi-chrome-devtools.json points here instead.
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
  # glm-5.3-flash is live on z.ai but not yet in pi's bundled catalog; this it
  # into the built-in zai provider, which keeps its baseUrl and auth
  home.file.".pi/agent/models.json" = {
    source = fileReference ./pi/models.json;
  };
  # auto-discovered location, so /reload picks up edits without a restart
  home.file.".pi/agent/extensions" = {
    source = fileReference ./pi/extensions;
    recursive = true;
  };
  # pi-starship's footer config: the bundled catppuccin-powerline preset, seeded
  # here rather than picked through /starship so the choice is versioned. Its
  # mocha palette matches the tmux theme in nix/tmux.nix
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
  # herdr also writes its SessionStart hook here, through the link like config.toml
  home.file.".codex/hooks.json" = {
    source = fileReference ./codex/hooks.json;
  };
  home.file.".codex/AGENTS.md" = {
    source = fileReference ./claude/CLAUDE.md;
  };
  # codex has no config key for extra skill roots, so the whole directory is
  # linked rather than one entry per skill - that way hand-written skills placed
  # next to the upstream ones reach codex too, as they already do pi and zcode
  home.file.".codex/skills".source =
    config.lib.file.mkOutOfStoreSymlink
      "${pkgs.lib.removeSuffix "/" homeDirectory}/.claude/skills";

  # same missing-proxy problem as the claude wrapper above
  home.file.".local/share/bin/codex" = pkgs.lib.mkIf proxy {
    source = fileReference ./codex/codex;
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
    "tmuxinator" = {
      source = fileReference ./tmuxinator;
      recursive = true;
    };
    "gh/config.yml" = {
      source = fileReference ./gh/config.yml;
    };
    # single files, not the whole dir: opencode keeps auth and state alongside them
    "opencode/opencode.jsonc" = {
      source = fileReference ./opencode/opencode.jsonc;
    };
    # generated rather than symlinked so the plugin's store path can be
    # interpolated; opencode ignores an npm spec here however it is installed,
    # so the path is the only thing that works. Theme matches nix/tmux.nix and
    # pi/pi-starship.toml
    "opencode/tui.json".text = builtins.toJSON {
      "$schema" = "https://opencode.ai/tui.json";
      theme = "catppuccin";
      # ctrl+t is the herdr prefix (herdr/config.toml), so opencode never
      # receives it; <leader>v is free (leader is ctrl+x)
      keybinds.variant_cycle = "<leader>v";
      # same story with ctrl+p, taken by herdr's previous_agent (herdr/config.toml)
      keybinds.command_list = "<leader>p";
      plugin = [
        # relative to this file, so it resolves the same on darwin
        "./plugins/quota-status.js"
        "./plugins/herdr-tab-name.js"
      ];
    };
    # symlinked, not generated, so edits are live without a switch
    "opencode/plugins/quota-status.js" = {
      source = fileReference ./opencode/plugins/quota-status.js;
    };
    "opencode/plugins/herdr-tab-name.js" = {
      source = fileReference ./opencode/plugins/herdr-tab-name.js;
    };
    # single file, not the whole dir: herdr keeps its socket in ~/.config/herdr
    "herdr/config.toml" = {
      source = fileReference ./herdr/config.toml;
    };
    # one-shot stats line for the [ui] tab_bar_right entry in herdr/config.toml
    "herdr/sysstats.sh" = {
      source = fileReference ./herdr/sysstats.sh;
    };
    # prefix+z launcher, bound under [[keys.command]] in herdr/config.toml
    "herdr/new-zcode-tab.sh" = {
      source = fileReference ./herdr/new-zcode-tab.sh;
    };
  };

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
        Environment = [ "PATH=${config.home.profileDirectory}/bin" ];
        ExecStart = "${config.home.profileDirectory}/bin/npx -y vibe-annotations-server start";
        ExecStop = "${config.home.profileDirectory}/bin/npx -y vibe-annotations-server stop";
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };

  # Let Home Manager install and manage itself.
  programs.home-manager.enable = true;
}
