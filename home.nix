{ config
, pkgs
, useSymlinks
, homeDirectory
, username
, dotfilesDirectory
, multiplexer
, onLinux
, onDarwin
, llmAgents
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
  ];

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
    herdr # Multiplexer/runtime hosting coding-agent terminals
    gh # GitHub client
    gnupg # GPG (pinentry installed per-platform below)
    gitlab-runner # GitLab CI runner (registered locally, runs via launchd)
    gdu # Disk Usage
    radare2
    rtk # Improved CLI tools for LLMs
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

    kubectl
    kubevpn
    fluxcd
    sops
    postgresql_16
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
    nodejs
    yarn
    bun
    fnm # like nvm, but better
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
  ]) ++ onDarwin (with pkgs.unstable; [
    pinentry_mac
  ]);

  # selects which multiplexer zsh autostarts (zsh/soft/multiplexer.zsh)
  home.sessionVariables = {
    TERMINAL_MULTIPLEXER = multiplexer;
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

  # Claude Code and pi both keep state next to their config, so only the config
  # files are linked here - credentials, history, projects and plugins stay
  # machine-local. Symlinked rather than generated so each agent can still write
  # back (Claude Code's /config, pi's /settings and `pi install`) into the repo.
  home.file.".claude/CLAUDE.md" = {
    source = fileReference ./claude/CLAUDE.md;
  };
  # CLAUDE.md pulls this in with `@RTK.md`, so it has to sit beside it
  home.file.".claude/RTK.md" = {
    source = fileReference ./claude/RTK.md;
  };
  home.file.".claude/settings.json" = {
    source = fileReference ./claude/settings.json;
  };
  home.file.".claude/keybindings.json" = {
    source = fileReference ./claude/keybindings.json;
  };
  home.file.".claude/skills" = {
    source = fileReference ./claude/skills;
    recursive = true;
  };
  # settings.json references these by path, so they have to travel with it
  home.file.".claude/hooks" = {
    source = fileReference ./claude/hooks;
    recursive = true;
  };
  home.file.".claude/statusline.py" = {
    source = fileReference ./claude/statusline.py;
  };

  # pi keeps its state in ~/.pi/agent, not XDG
  home.file.".pi/agent/settings.json" = {
    source = fileReference ./pi/settings.json;
  };
  # glm-5.3 is live on z.ai but not yet in pi's bundled catalog; this merges it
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

  # Let Home Manager install and manage itself.
  programs.home-manager.enable = true;
}
