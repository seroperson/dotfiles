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
    # pinned to a preview tag: bumps are explicit - pick the newest tag at
    # https://github.com/herdrdev/herdr/releases and swap it below
    herdr = {
      url = "github:herdrdev/herdr/preview-2026-08-17-1147e60bc0a4";
    };
    # not in nixpkgs and ships no nix expression; source-only input built in
    # home.nix via rustPlatform.buildRustPackage
    agf = {
      url = "github:subinium/agf/v0.14.1";
      flake = false;
    };
    # not in nixpkgs and ships no nix expression; built in nix/guard.nix. Pinned
    # to a commit rather than a tag: upstream tags lag the manifest by releases
    dcg = {
      url = "github:Dicklesworthstone/destructive_command_guard/061426c8b0885fd2d65349c1d411c41ee419ba70";
      flake = false;
    };
    # the design skills shared by Claude Code, pi and zcode; source-only input
    # (no nix expression upstream), deployed by nix/claude-skills.nix. Tracks
    # the default branch: this is prose and data, not a binary, so a bad bump
    # is visible immediately and reverted by rolling flake.lock back
    ui-ux-pro-max = {
      url = "github:nextlevelbuilder/ui-ux-pro-max-skill";
      flake = false;
    };
  };

  outputs = { self, nixpkgs, nixpkgs-unstable, home-manager, nix-claude-code, llm-agents, herdr, agf, dcg, ui-ux-pro-max, ... }:
    let
      # linux is the system used for the preview-only outputs (devShell + docker)
      linuxSystem = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${linuxSystem};

      myHomeManagerConfiguration = { system, useSymlinks, homeDirectory, username, dotfilesDirectory, multiplexer ? "herdr" }:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        home-manager.lib.homeManagerConfiguration {
          inherit pkgs;
          extraSpecialArgs = {
            inherit useSymlinks homeDirectory username dotfilesDirectory multiplexer;
            llmAgents = llm-agents.packages.${system};
            herdrUpstream = herdr.packages.${system}.herdr;
            agfSrc = agf;
            dcgSrc = dcg;
            skillsSrc = ui-ux-pro-max;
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
                  tmux = nixpkgs-unstable.legacyPackages.${system}.tmux;
                  unstable = import nixpkgs-unstable {
                    inherit (self.stdenv.hostPlatform) system;
                    inherit (self) config;
                    # rtk 0.43.0 test build fails under -D warnings (upstream
                    # dead-code in the test cfg); skip its check phase until fixed
                    overlays = [
                      (final: prev: {
                        rtk = prev.rtk.overrideAttrs (_: { doCheck = false; });
                      })
                    ];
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
        };
        "seroperson@darwin" = myHomeManagerConfiguration {
          system = "aarch64-darwin";
          useSymlinks = true;
          homeDirectory = "/Users/daniil.sivak";
          # login name is daniil.sivak.2 though $HOME is /Users/daniil.sivak;
          # home-manager asserts $USER == username
          username = "daniil.sivak.2";
          dotfilesDirectory = "/Users/daniil.sivak/.dotfiles";
        };
      };
    };
}
