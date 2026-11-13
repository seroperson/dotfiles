{ config, pkgs, homeDirectory, ... }:
let
  home = pkgs.lib.removeSuffix "/" homeDirectory;
  # /mnt/d, not the ext4 root: a repo inside the vhdx dies with the vhdx
  repo = "/mnt/d/wsl-backups/restic";
  retention = [
    "--keep-hourly 24"
    "--keep-daily 14"
    "--keep-weekly 8"
    "--keep-monthly 12"
  ];

  # the latest snapshot copied into a fresh repo keeps the archive encrypted
  # with the same password, and wslconfig goes first so tar.exe -q finds it fast
  # staged on D: since a copy under ~/.cache grows the vhdx, which never shrinks
  archiveScript = pkgs.writeShellApplication {
    name = "wsl-backup-archive";
    runtimeInputs = [ pkgs.unstable.restic pkgs.gnutar pkgs.coreutils ];
    text = ''
      dir=/mnt/d/wsl-backups
      work=$dir/archive-work
      pw=${home}/.config/restic/password
      rm -rf "$work" "$dir/wsl-backup.tar.part"
      mkdir -p "$work"
      # the fresh repo gets a new id every run, so a cache for it is never reused
      restic --no-cache -r "$work/repo" init --from-repo "$dir/restic" \
        --from-password-file "$pw" --password-file "$pw" --copy-chunker-params
      restic --no-cache -r "$work/repo" copy --from-repo "$dir/restic" \
        --from-password-file "$pw" --password-file "$pw" --retry-lock 1h latest
      if [ -f "$dir/wslconfig" ]; then cp "$dir/wslconfig" "$work/wslconfig"; else touch "$work/wslconfig"; fi
      # D: cannot hold the old archive, the work copy and the new archive at once
      rm -f "$dir/wsl-backup.tar"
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
  # unreadable, which is no reason to mark the hourly unit failed
  systemd.user.services = pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
    restic-backups-local.Service.SuccessExitStatus = "3";
    # caps page cache too, which WSL otherwise keeps pinned on the Windows side
    restic-backups-local.Service.MemoryHigh = "2G";
    # the module sets %C, which for a user unit is the bare ~/.cache; %C/restic is where manual runs cache too
    restic-backups-local.Service.Environment = pkgs.lib.mkAfter [ "RESTIC_CACHE_DIR=%C/restic" ];
    restic-check-local = {
      Unit.Description = "Verify the restic repository";
      # timers that fire together on boot queue both, and a backup cannot wait out check's exclusive lock
      Unit.After = [ "restic-backups-local.service" ];
      Service = {
        Type = "oneshot";
        Environment = [ "RESTIC_CACHE_DIR=%C/restic" ];
        # a prune after every hourly backup cost about as much CPU as the backup itself
        ExecStart = [
          "${pkgs.lib.getExe pkgs.unstable.restic} -r ${repo} --password-file ${home}/.config/restic/password --retry-lock 1h forget --prune ${pkgs.lib.concatStringsSep " " retention}"
          "${pkgs.lib.getExe pkgs.unstable.restic} -r ${repo} --password-file ${home}/.config/restic/password --retry-lock 1h check"
        ];
        MemoryHigh = "2G";
      };
    };
    # restore-wsl.cmd falls back to this single file when no restic folder
    # sits next to it, so a new machine needs just the two files
    wsl-backup-archive = {
      Unit.Description = "Pack the latest restic snapshot into wsl-backup.tar";
      Service = {
        Type = "oneshot";
        ExecStart = pkgs.lib.getExe archiveScript;
        MemoryHigh = "2G";
      };
    };
  };

  systemd.user.timers = pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
    restic-check-local = {
      Unit.Description = "Daily restic repository check";
      Timer = {
        # mid-hour, clear of the hourly backup and of the archive's 00:00-00:30 window
        OnCalendar = "*-*-* 00:45:00";
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };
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
      repository = repo;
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
        profile=$(/mnt/c/Windows/System32/cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r') || true
        install -m644 "$(/usr/bin/wslpath "$profile")/.wslconfig" /mnt/d/wsl-backups/wslconfig || true
      '';

      exclude = [
        "${home}/.cache"
        "${home}/.ivy2"
        "${home}/.m2/repository"
        "${home}/.npm"
        "${home}/.npm-global"
        "${home}/.prefect"
        "${home}/.sbt"
        "${home}/.vscode-server"
        "${home}/.config/chromium"
        "${home}/.local/share/nvim"
        "${home}/.local/share/pnpm"
        "${home}/.local/share/python-venv"
        "${home}/.local/share/uv"
        "${home}/venv"
        "${home}/Downloads/**/*.mp3"
        "${home}/Downloads/**/*.mp4"
        "${home}/nltk_data"
        "${home}/.ansible/collections"
        "${home}/.eclipse"
        "${home}/.zcode/cli"
        "${home}/.kube/cache"
        "${home}/.kubevpn/log"
        "${home}/.local/share/metals"
        "${home}/.local/share/rtk"
        "${home}/.local/share/zgenom"
        "${home}/.local/share/zim"
        "${home}/*.trace.json"
        "${home}/**/*.log"
        "${home}/**/scratchpad/artifacts"
        "${home}/hunt-re/**/*.pkl"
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
        "${home}/.local/share/opencode/snapshot"
        "${home}/.local/share/opencode/repos"
        "${home}/.local/share/opencode/log"
        "${home}/.local/state/nix"
        # git checkouts whose commits live in the main repo; they were 3/4 of the files every hourly run walked
        "${home}/**/.claude/worktrees"
        "${home}/.cargo/registry"
        "${home}/go/pkg"
        "${home}/.codex/.tmp"
        "${home}/.dotnet/sdk"
        "${home}/.triton/cache"
        "${home}/.nuget/packages"
        "${home}/.local/share/video-guru/venvs"
      ];

      # pruneOpts or checkOpts would run after every hourly backup, restic-check-local does both daily
      runCheck = false;
      pruneOpts = [ ];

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
