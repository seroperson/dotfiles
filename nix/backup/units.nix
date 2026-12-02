# Build just the six Home Manager unit fragments, without evaluating private
# modules or constructing/activating the rest of the home configuration.
{ flake ? builtins.getFlake "git+file://${toString ../..}" }:
let
  inherit (flake.inputs) nixpkgs nixpkgs-unstable home-manager;
  system = "x86_64-linux";
  pkgs = import nixpkgs { inherit system; };
  homeDirectory = "/home/seroperson";
  hm = import (home-manager + "/modules") {
    inherit pkgs;
    extraSpecialArgs = { inherit homeDirectory; };
    configuration = {
      imports = [ ../backup.nix ];
      home = { inherit homeDirectory; username = "seroperson"; stateVersion = "25.11"; };
      nixpkgs.overlays = [ (_: _: { unstable = import nixpkgs-unstable { inherit system; }; }) ];
    };
  };
  units = pkgs.lib.concatMap (job: [ "${job}.service" "${job}.timer" ])
    [ "restic-backups-local" "restic-check-local" "wsl-backup-archive" ];
in
pkgs.linkFarm "wsl-backup-units" (map (name: {
  inherit name;
  path = hm.config.xdg.configFile."systemd/user/${name}".source;
}) units)
