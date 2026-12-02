# nix-instantiate --eval --readonly-mode --strict --json test-policy.nix \
#   --arg nixpkgs /path/to/nixpkgs --arg homeManager /path/to/home-manager | jq -r . | bash
{ nixpkgs, homeManager }:
let
  pkgs = import nixpkgs { system = "x86_64-linux"; };
  homeDirectory = "/home/fixture";
  hm = import (homeManager + "/modules") {
    inherit pkgs;
    extraSpecialArgs = { inherit homeDirectory; };
    configuration = {
      imports = [ ../backup.nix ];
      nixpkgs.overlays = [ (_: prev: { unstable.restic = prev.restic; }) ];
      home = { inherit homeDirectory; username = "fixture"; stateVersion = "26.05"; };
    };
  };
  inherit (hm.config.systemd.user) services timers;
  names = [ "restic-backups-local" "restic-check-local" "wsl-backup-archive" ];
  repo = "/mnt/d/wsl-backups/restic/config";
  pause = "!${homeDirectory}/.local/state/wsl-backup.paused";
  legacy = "!${homeDirectory}/.config/systemd/user/restic-backups-local.service.d/95-tier-a-excludes.conf";
  allGuarded = builtins.all (name:
    services.${name}.Unit.ConditionPathExists == pause &&
    services.${name}.Unit.AssertPathIsMountPoint == "/mnt/d" &&
    services.${name}.Unit.AssertFileNotEmpty == "${homeDirectory}/.config/restic/password" &&
    services.${name}.Unit.AssertPathExists == [ repo legacy ] &&
    timers.${name}.Unit.ConditionPathExists == [ pause repo ] &&
    timers.${name}.Unit.ConditionFileNotEmpty == "${homeDirectory}/.config/restic/password" &&
    timers.${name}.Unit.ConditionPathIsMountPoint == "/mnt/d"
  ) names;
  service = services.restic-backups-local.Service;
  backup = hm.config.services.restic.backups.local;
  recorded = builtins.replaceStrings
    [ (pkgs.lib.getExe hm.pkgs.bash) (pkgs.lib.getExe backup.package) ]
    [ "bash" "record_argv" ] (builtins.head service.ExecStart);
in
assert allGuarded;
assert !(service ? SuccessExitStatus);
assert !backup.initialize;
assert builtins.length service.ExecStart == 1;
assert pkgs.lib.hasPrefix "bash -c " recorded && pkgs.lib.hasInfix "record_argv backup" recorded;
''
  set -eu
  record_argv() {
    [[ $# == 4 && $1 == backup &&
       $2 == "--exclude-file=/run/user/$UID/restic-backups-local/tier-a-excludes" &&
       $3 == --exclude-file=/nix/store/*-exclude-patterns &&
       $4 == "--files-from=/run/user/$UID/restic-backups-local/includes" ]]
  }
  export -f record_argv
  ${recorded}
  echo 'PASS guards and generated backup argv'
''
