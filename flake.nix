{
  description = "Home Manager configuration of seroperson";

  nixConfig = {
    experimental-features = [ "nix-command" "flakes" ];
    extra-substituters = [ "https://cache.numtide.com" ];
    extra-trusted-public-keys = [ "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=" ];
  };

  inputs = {
    # Specify the source of Home Manager and Nixpkgs.
    nixpkgs = {
      url = "github:nixos/nixpkgs/release-26.05";
    };
    nixpkgs-unstable = {
      url = "github:nixos/nixpkgs/nixos-unstable";
    };
    home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-claude-code = {
      url = "github:ryoppippi/nix-claude-code";
    };
    # bumps coding agents daily, so pi lands here days before nixpkgs-unstable.
    llm-agents = {
      url = "github:numtide/llm-agents.nix";
    };
    hermes-agent = {
      url = "github:NousResearch/hermes-agent/v0.23.2";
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
    omp = {
      url = "github:can1357/oh-my-pi/v18.22.2";
    };
  };

  outputs = { self, nixpkgs, nixpkgs-unstable, home-manager, nix-claude-code, llm-agents, hermes-agent, xmcp, threads-mcp, omp, ... }:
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
            herdrUpstream = nixpkgs-unstable.legacyPackages.${system}.herdr;
            binaryPackages = import ./nix/binaries.nix { inherit pkgs; };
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
