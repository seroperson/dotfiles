{ config, pkgs, homeDirectory, ... }:
let
  home = pkgs.lib.removeSuffix "/" homeDirectory;

  # the latest snapshot copied into a fresh repo keeps the archive encrypted
  # with the same password, and wslconfig goes first so tar.exe -q finds it fast
  archiveScript = pkgs.writeShellApplication {
    name = "wsl-backup-archive";
    runtimeInputs = [ pkgs.unstable.restic pkgs.gnutar pkgs.coreutils ];
    text = ''
      dir=/mnt/d/wsl-backups
      work=${home}/.cache/wsl-backup-archive
      pw=${home}/.config/restic/password
      rm -rf "$work"
      mkdir -p "$work"
      restic -r "$work/repo" init --from-repo "$dir/restic" \
        --from-password-file "$pw" --password-file "$pw" --copy-chunker-params
      restic -r "$work/repo" copy --from-repo "$dir/restic" \
        --from-password-file "$pw" --password-file "$pw" --retry-lock 1h latest
      if [ -f "$dir/wslconfig" ]; then cp "$dir/wslconfig" "$work/wslconfig"; else touch "$work/wslconfig"; fi
      tar -cf "$dir/wsl-backup.tar.part" -C "$work" wslconfig repo
      mv -f "$dir/wsl-backup.tar.part" "$dir/wsl-backup.tar"
      rm -rf "$work"
    '';
  };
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
    # restore-wsl.cmd falls back to this single file when no restic folder
    # sits next to it, so a new machine needs just the two files
    wsl-backup-archive = {
      Unit.Description = "Pack the latest restic snapshot into wsl-backup.tar";
      Service = {
        Type = "oneshot";
        ExecStart = pkgs.lib.getExe archiveScript;
      };
    };
  };

  systemd.user.timers = pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
    wsl-backup-archive = {
      Unit.Description = "Daily wsl-backup.tar refresh";
      Timer = {
        OnCalendar = "daily";
        Persistent = true;
        RandomizedDelaySec = "30m";
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };

  services.restic.backups = pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
    local = {
      package = pkgs.unstable.restic;
      # /mnt/d, not the ext4 root: a repo inside the vhdx dies with the vhdx
      repository = "/mnt/d/wsl-backups/restic";
      passwordFile = "${home}/.config/restic/password";
      initialize = true;

      paths = [ home ];

      # windows/restore-wsl.cmd rebuilds the distro from this repo, so the repo
      # carries it along with what lives outside $HOME
      backupPrepareCommand = ''
        set -euo pipefail
        mkdir -p ${home}/.local/state/wsl-restore /mnt/d/wsl-backups
        /usr/bin/pacman -Qqen > ${home}/.local/state/wsl-restore/pacman-native.txt
        /usr/bin/pacman -Qqem > ${home}/.local/state/wsl-restore/pacman-foreign.txt || true
        install -m644 ${../windows/restore-wsl.cmd} /mnt/d/wsl-backups/restore-wsl.cmd
        install -m644 /mnt/c/Users/seroperson/.wslconfig /mnt/d/wsl-backups/wslconfig || true
      '';

      exclude = [
        "${home}/.cache"
        "${home}/.cargo/registry"
        "${home}/.dotnet"
        "${home}/.ivy2"
        "${home}/.m2/repository"
        "${home}/.npm"
        "${home}/.npm-global"
        "${home}/.nuget"
        "${home}/.prefect"
        "${home}/.rbenv/versions"
        "${home}/.rustup"
        "${home}/.sbt"
        "${home}/.vscode-server"
        "${home}/.config/chromium"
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
        "${home}/Downloads/**/*.mp3"
        "${home}/Downloads/**/*.mp4"
        "${home}/nltk_data"
        "${home}/.ansible/collections"
        "${home}/.bundle/cache"
        "${home}/.cargo/bin"
        "${home}/.eclipse"
        "${home}/.gem"
        "${home}/.zcode/cli"
        "${home}/.codex/.tmp"
        "${home}/.kube/cache"
        "${home}/.kubevpn/log"
        "${home}/.local/share/metals"
        "${home}/.local/share/rtk"
        "${home}/.local/share/zgenom"
        "${home}/.local/share/zim"
        "${home}/*.trace.json"
        "${home}/**/*.log"
        "${home}/**/vendor/cache"
        "${home}/**/node_modules"
        "${home}/**/target"
        "${home}/**/build"
        "${home}/**/dist"
        "${home}/**/.venv"
        "${home}/**/.venv-*"
        "${home}/**/obj"
        "${home}/**/bin/Debug"
        "${home}/**/bin/Release"
        "${home}/**/__pycache__"
        "${home}/**/.mypy_cache"
        "${home}/**/.pytest_cache"
        "${home}/**/.ruff_cache"
        "${home}/**/.svelte-kit"
        "${home}/**/.next"
        "${home}/**/.gradle"
        "${home}/**/.metals"
        "${home}/**/.bloop"
        "${home}/**/.bsp"
        "${home}/**/vendor/bundle"
        "${home}/.claude/plugins/cache"
        "${home}/.claude/file-history"
        "${home}/.claude/jobs/*/tmp"
        "${home}/.claude/projects/*/*/tool-results"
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
