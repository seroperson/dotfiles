{ config, pkgs, homeDirectory, ... }:
let
  home = pkgs.lib.removeSuffix "/" homeDirectory;
  bin = "${config.home.profileDirectory}/bin";

  # `nix-collect-garbage -d` is age-agnostic: it drops every non-current
  # generation of every profile, leaving no rollback at all
  nixGc = pkgs.writeShellScript "nix-gc" ''
    export PATH=${bin}:$PATH
    nix-collect-garbage --delete-older-than 14d
  '';

  # only each tool's own prune subcommand - no rm -rf in an unattended timer
  pruneCaches = pkgs.writeShellScript "prune-caches" ''
    export PATH=${bin}:$PATH
    npm cache clean --force || true
    uv cache prune || true
    pnpm store prune || true
    pip cache purge || true
    bun pm cache rm || true
    journalctl --user --vacuum-time=7d || true
  '';

  storeOptimise = pkgs.writeShellScript "nix-store-optimise" ''
    export PATH=${bin}:$PATH
    nix store optimise
  '';

  # the ext4.vhdx lives on D:, which fills long before the 1 TB virtual disk does
  diskGuard = pkgs.writeShellScript "disk-guard" ''
    export PATH=${bin}:$PATH
    state="''${XDG_STATE_HOME:-$HOME/.local/state}/disk-guard"
    mkdir -p "$state"
    gb() { df --output="$1" -B1G "$2" | tail -1 | tr -d ' '; }
    used=$(gb used /)
    prev=$(cat "$state/used" 2>/dev/null || echo "$used")
    echo "$used" > "$state/used"
    if [ $((used - prev)) -ge 40 ]; then
      why="WSL disk grew $((used - prev)) GB in 15 minutes"
    elif [ "$(gb avail /mnt/d)" -lt 50 ] && [ -z "$(find "$state/acted" -mmin -360 2>/dev/null)" ]; then
      why="D: has $(gb avail /mnt/d) GB free"
    else
      exit 0
    fi
    touch "$state/acted"
    freed=$(nix-store --gc 2>&1 | tail -1)
    gb used / > "$state/used"
    echo "$why; $freed"
    herdr notification show "Disk guard: $why" \
      --body "nix GC: $freed; $(gb used /) GB used now. Check /tmp, docker volumes and /nix/store" || true
  '';

  mkUnit = description: script: {
    Unit.Description = description;
    Service = {
      Type = "oneshot";
      ExecStart = "${script}";
      # caps page cache too, which WSL otherwise keeps pinned on the Windows side
      MemoryHigh = "1G";
    };
  };

  mkTimer = description: calendar: {
    Unit.Description = description;
    Timer = {
      OnCalendar = calendar;
      Persistent = true;
      RandomizedDelaySec = "30m";
    };
    Install.WantedBy = [ "timers.target" ];
  };
in
{
  systemd.user.services = pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
    nix-gc = mkUnit "Collect nix garbage older than 14 days" nixGc;
    prune-caches = mkUnit "Prune regenerable toolchain caches" pruneCaches;
    nix-store-optimise = mkUnit "Hardlink duplicate nix store paths" storeOptimise;
    disk-guard = mkUnit "Collect nix garbage when the disk grows fast or D: runs low" diskGuard;
  };

  systemd.user.timers = pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
    nix-gc = mkTimer "Weekly nix garbage collection" "weekly";
    prune-caches = mkTimer "Monthly toolchain cache prune" "monthly";
    nix-store-optimise = mkTimer "Monthly nix store deduplication" "monthly";
    # monotonic and unrandomized, since the growth check compares against the previous run
    disk-guard = {
      Unit.Description = "Disk guard every 15 minutes";
      Timer = {
        OnBootSec = "5min";
        OnUnitActiveSec = "15min";
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };

  # bun has no prune subcommand for its runtime transpiler cache, `bun pm cache rm` only empties the install cache
  systemd.user.tmpfiles.rules = pkgs.lib.optionals pkgs.stdenv.isLinux [ "e %C/bun/@t@ - - - 30d" ];

  # sweeps that rm -rf stay manual: `just sweep-builds`
  home.file.".local/share/bin/sweep-builds" = pkgs.lib.mkIf pkgs.stdenv.isLinux {
    text = ''
      #!${pkgs.bash}/bin/bash
      set -euo pipefail
      ${pkgs.findutils}/bin/find ${home}/Development -maxdepth 4 -type d \
        -name node_modules -mtime +30 -prune -print -exec rm -rf {} +
      ${pkgs.findutils}/bin/find ${home}/Development -maxdepth 6 -type d \
        -name target -mtime +14 -prune -print -exec rm -rf {} +
    '';
    executable = true;
  };
}
