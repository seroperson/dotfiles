{
  description = "Home Manager configuration of seroperson";

  nixConfig = {
    experimental-features = [ "nix-command" "flakes" ];
  };

  inputs = {
    # Specify the source of Home Manager and Nixpkgs.
    nixpkgs = {
      url = "github:nixos/nixpkgs/release-25.11";
    };
    nixpkgs-unstable = {
      url = "github:nixos/nixpkgs/nixos-unstable";
    };
    home-manager = {
      url = "github:nix-community/home-manager/release-25.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-claude-code = {
      url = "github:ryoppippi/nix-claude-code";
    };
    # bumps coding agents daily, so pi lands here days before nixpkgs-unstable.
    # deliberately not following our nixpkgs: its npmDepsHash values are computed
    # with fetcherVersion = 2, which release-25.11's fetchNpmDeps predates
    llm-agents = {
      url = "github:numtide/llm-agents.nix";
    };
    # tracks herdr master, which carries features (tab_bar_right) and fixes
    # weeks before they reach a stable release and then nixpkgs-unstable; no
    # binary cache, so each bump is a ~6min source build on this machine.
    # deliberately not following our nixpkgs: the build pins its own
    # nixpkgs-unstable + rust-overlay toolchain
    # pinned to a tag (preview or release): bumps are explicit - pick the newest
    # tag at https://github.com/herdrdev/herdr/releases and swap it below
    herdr = {
      url = "github:herdrdev/herdr/v0.9.3";
    };
    # not in nixpkgs and ships no nix expression; source-only input built in
    # home.nix via rustPlatform.buildRustPackage
    agf = {
      url = "github:subinium/agf/v0.15.1";
      flake = false;
    };
    # not in nixpkgs and ships no nix expression; built in nix/guard.nix. Pinned
    # to a commit rather than a tag: upstream tags lag the manifest by releases
    dcg = {
      url = "github:Dicklesworthstone/destructive_command_guard/5ed0250a5a3811bdb639dde128fd0d3872a9de8f";
      flake = false;
    };
    # ships its own Home Manager module, imported in nix/hermes.nix. Pinned to a
    # main commit: the newest tag (v2026.9.24) predates its GLM-5.3 thinking fix.
    # deliberately not following our nixpkgs: its uv2nix build pins nixos-unstable
    hermes-agent = {
      url = "github:NousResearch/hermes-agent/0670ba45240b734c1e6f6d1d5ead87233f37df49";
    };
    # X's official MCP server: a bare server.py with no tags or nix expression;
    # built and patched in nix/hermes.nix
    xmcp = {
      url = "github:xdevplatform/xmcp/63d34362d88ed9f94d54ccd5ecd5bb4d12e11759";
      flake = false;
    };
    # an unofficial Threads API MCP server: no tags, no lockfile, ships type
    # errors and a bin path that never compiled; built with both files patched
    # in nix/hermes.nix (see hermes/threads-mcp-package.json for the pins)
    threads-mcp = {
      url = "github:poisonstefani-dev/threads-mcp/fc21f137e8b2c660b0acbbc901be6d101ed958c4";
      flake = false;
    };
    # can1357's pi fork (binary `omp`); pinned to a release tag like herdr so
    # bumps stay explicit - its own HM module owns ~/.omp/agent/config.yml
    omp = {
      url = "github:can1357/oh-my-pi/v18.12.6";
    };
  };

  outputs = { self, nixpkgs, nixpkgs-unstable, home-manager, nix-claude-code, llm-agents, herdr, agf, dcg, hermes-agent, xmcp, threads-mcp, omp, ... }:
    let
      # linux is the system used for the preview-only outputs (devShell + docker)
      linuxSystem = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${linuxSystem};

      myHomeManagerConfiguration = { system, useSymlinks, homeDirectory, username, dotfilesDirectory, proxy ? false }:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        home-manager.lib.homeManagerConfiguration {
          inherit pkgs;
          extraSpecialArgs = {
            inherit useSymlinks homeDirectory username dotfilesDirectory proxy;
            llmAgents = llm-agents.packages.${system};
            herdrUpstream = herdr.packages.${system}.herdr;
            agfSrc = agf;
            dcgSrc = dcg;
            hermesAgent = hermes-agent;
            inherit omp;
            xmcpSrc = xmcp;
            threadsMcpSrc = threads-mcp;
            # platform package filters, used inline in home.nix as
            # `onLinux [ ... ]` / `onDarwin [ ... ]` (each yields [] off-platform)
            onLinux = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux;
            onDarwin = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isDarwin;
          };

          modules = [
            ./home.nix
            {
              nixpkgs.overlays = [
                nix-claude-code.overlays.default
                (self: super: rec {
                  myJdk = self.jdk21;
                  jdk = myJdk;
                  jre = myJdk;
                  mill = super.mill.override {
                    jre = myJdk;
                  };
                  unstable = import nixpkgs-unstable {
                    inherit (self.stdenv.hostPlatform) system;
                    inherit (self) config;
                  };
                })
              ];
            }
          ];
        };
    in
    {
      devShells.${linuxSystem}.default = pkgs.mkShell rec {
        homeDirectory = builtins.getEnv "HOME";
        username = builtins.getEnv "USER";

        activationPackage = (myHomeManagerConfiguration {
          inherit homeDirectory username;
          system = linuxSystem;
          useSymlinks = false;
          dotfilesDirectory = "";
        }).activationPackage;

        buildInputs = [
          activationPackage
          pkgs.nix
        ];

        shellHook = ''
          export HOME=${homeDirectory}
          export USER=${username}
          # Fixes `Could not find suitable profile directory` error
          mkdir -p ${homeDirectory}/.local/state/nix/profiles
          ${activationPackage}/activate
          # Run zsh and then exit
          IS_PREVIEW=1 exec $HOME/.nix-profile/bin/zsh
        '';
      };

      packages.${linuxSystem}.docker = (import ./nix/docker.nix {
        pkgs = pkgs;
        name = "seroperson.me/dotfiles";
        tag = "latest";
        extraPkgs = with pkgs; [
          git
          ps
          gnused
          coreutils
        ];

        extraContents = [
          (myHomeManagerConfiguration {
            system = linuxSystem;
            useSymlinks = false;
            homeDirectory = "/root";
            username = "root";
            dotfilesDirectory = "";
          }).activationPackage
        ];
        extraEnv = [ "IS_PREVIEW=1" ];
        rootShell = "/root/.nix-profile/bin/zsh";
        cmd = [ "/bin/sh" "-c" "/activate && exec /root/.nix-profile/bin/zsh" ];
        nixConf = {
          allowed-users = [ "*" ];
          experimental-features = [
            "nix-command"
            "flakes"
          ];
          max-jobs = [ "auto" ];
          sandbox = "false";
          trusted-users = [
            "root"
          ];
        };
      });

      homeConfigurations = {
        "seroperson" = myHomeManagerConfiguration {
          system = linuxSystem;
          useSymlinks = true;
          homeDirectory = "/home/seroperson/";
          username = "seroperson";
          dotfilesDirectory = "/home/seroperson/.dotfiles";
          proxy = false;
        };
        "seroperson@darwin" = myHomeManagerConfiguration {
          system = "aarch64-darwin";
          useSymlinks = true;
          homeDirectory = "/Users/daniil.sivak";
          # login name is daniil.sivak.2 though $HOME is /Users/daniil.sivak;
          # home-manager asserts $USER == username
          username = "daniil.sivak.2";
          dotfilesDirectory = "/Users/daniil.sivak/.dotfiles";
          proxy = true;
        };
      };
    };
}
