{ config, pkgs, homeDirectory, ... }:
let
  home = pkgs.lib.removeSuffix "/" homeDirectory;
in
{
  # the module's `package` option is only used by its unit, so the CLI has to be
  # installed separately for `just backup-list` and manual restores
  home.packages = [ pkgs.unstable.restic ];

  services.restic.enable = pkgs.stdenv.isLinux;

  # restic exits 3 when the backup succeeded but some source file was
  # unreadable; without this the unit aborts before its later ExecStart lines
  # and `forget --prune` never runs, so snapshots accumulate forever
  systemd.user.services = pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
    restic-backups-local.Service.SuccessExitStatus = "3";
  };

  services.restic.backups = pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
    local = {
      package = pkgs.unstable.restic;
      # /mnt/d, not the ext4 root: a repo inside the vhdx dies with the vhdx
      repository = "/mnt/d/wsl-backups/restic";
      passwordFile = "${home}/.config/restic/password";
      initialize = true;

      paths = [ home ];

      exclude = [
        "${home}/.cache"
        "${home}/.cargo/registry"
        "${home}/.dotnet"
        "${home}/.gradle/caches"
        "${home}/.gradle/wrapper/dists"
        "${home}/.ivy2/cache"
        "${home}/.m2/repository"
        "${home}/.npm"
        "${home}/.npm-global"
        "${home}/.nuget"
        "${home}/.prefect"
        "${home}/.rbenv/versions"
        "${home}/.rustup"
        "${home}/.sbt/boot"
        "${home}/.vscode-server"
        "${home}/.local/share/gem"
        "${home}/.local/share/nvim"
        "${home}/.local/share/NuGet"
        "${home}/.local/share/pnpm"
        "${home}/.local/share/python-venv"
        "${home}/.local/share/radare2"
        "${home}/.local/share/suiup"
        "${home}/.local/share/uv"
        "${home}/venv"
        "${home}/go/pkg"
        "${home}/Development/**/node_modules"
        "${home}/Development/**/target"
        "${home}/Development/**/build"
        "${home}/Development/**/dist"
        "${home}/Development/**/.venv"
        "${home}/.claude/plugins/cache"
        "${home}/.claude/shell-snapshots"
        "${home}/.pi/agent/npm"
        "${home}/.local/state/nix"
      ];

      pruneOpts = [
        "--keep-hourly 24"
        "--keep-daily 14"
        "--keep-weekly 8"
        "--keep-monthly 12"
      ];

      timerConfig = {
        OnCalendar = "hourly";
        Persistent = true;
        RandomizedDelaySec = "10m";
      };
    };
  };

  # a key that exists only on the machine it protects is not a backup, so the
  # generated one is announced once and must be copied off-machine by hand
  home.activation.ensureResticPassword = pkgs.lib.mkIf pkgs.stdenv.isLinux (
    config.lib.dag.entryAfter [ "writeBoundary" ] ''
      run mkdir -p ${home}/.config/restic
      if [ ! -s ${home}/.config/restic/password ]; then
        ${pkgs.openssl}/bin/openssl rand -base64 32 \
          > ${home}/.config/restic/password
        run chmod 600 ${home}/.config/restic/password
        echo "restic: generated ${home}/.config/restic/password"
        echo "restic: copy it into your password manager now - without it the"
        echo "restic: snapshots on /mnt/d can never be decrypted"
      fi
    ''
  );
}
