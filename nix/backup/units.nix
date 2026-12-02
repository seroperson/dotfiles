{ flake ? builtins.getFlake "git+file://${toString ../..}" }:
let
  hm = flake.homeConfigurations.seroperson;
  units = hm.pkgs.lib.concatMap (job: [ "${job}.service" "${job}.timer" ])
    [ "restic-backups-local" "restic-check-local" "wsl-backup-archive" ];
in
hm.pkgs.linkFarm "wsl-backup-units" (map (name: {
  inherit name;
  path = hm.config.xdg.configFile."systemd/user/${name}".source;
}) units)
