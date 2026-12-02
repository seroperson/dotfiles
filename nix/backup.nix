{ pkgs, homeDirectory, ... }:
let
  home = pkgs.lib.removeSuffix "/" homeDirectory;
  letter = pkgs.lib.removeSuffix "\n" (builtins.readFile ./backup/drive-letter);
  mount = assert builtins.match "[D-Z]" letter != null; "/mnt/${pkgs.lib.toLower letter}";
  dir = "${mount}/wsl-backups";
  repo = "${dir}/restic";
  passwordFile = "${home}/.config/restic/password";
  retention = [
    # Partial/legacy snapshots must not displace the last known complete one
    "--group-by host,paths,tags"
    "--keep-last 1"
    "--keep-hourly 24"
    "--keep-daily 14"
    "--keep-weekly 8"
    "--keep-monthly 12"
  ];

  destinationCheck = pkgs.lib.getExe (pkgs.writeShellApplication {
    name = "wsl-backup-destination";
    runtimeInputs = [ pkgs.coreutils pkgs.util-linux pkgs.unstable.restic pkgs.jq ];
    text = ''
      set -- "$1" ${mount} ${letter} /mnt/c/Windows/System32/mountvol.exe
      ${builtins.readFile ./backup/destination.sh}
    '';
  });

  homeBackupRestic = pkgs.writeShellApplication {
    name = "wsl-home-restic";
    runtimeInputs = [ pkgs.unstable.restic pkgs.jq ];
    text = builtins.readFile ./backup/complete-backup.sh;
  };

  # a fresh repo keeps the archive encrypted with the same password
  # staged on the destination since a copy under ~/.cache grows the vhdx, which never shrinks
  archiveScript = pkgs.writeShellApplication {
    name = "wsl-backup-archive";
    runtimeInputs = [ pkgs.unstable.restic pkgs.gnutar pkgs.coreutils pkgs.jq ];
    text = ''
      set -- ${dir} ${pkgs.lib.escapeShellArg home}
      ${builtins.readFile ./backup/archive.sh}
    '';
  };

  # Do not create a repository in the VHDX under a missing Windows drive,
  # or automatically start jobs on a restored machine with no destination.
  notPaused = "!${home}/.local/state/wsl-backup.paused";
  backupTimer = {
    ConditionPathIsMountPoint = mount;
    ConditionFileNotEmpty = passwordFile;
    ConditionPathExists = [ notPaused "${repo}/config" "${home}/.config/restic/destination" ];
  };
  backupUnit = {
    ConditionPathExists = notPaused;
    AssertPathIsMountPoint = mount;
    AssertFileNotEmpty = passwordFile;
    AssertPathExists = [ "${repo}/config" "${home}/.config/restic/destination" "!${legacyOverride}" ];
  };
  # This old local override clears the generated ExecStart. Fail closed until
  # the owner retires it; the optional patterns file is now consumed below.
  legacyOverride = "${home}/.config/systemd/user/restic-backups-local.service.d/95-tier-a-excludes.conf";

in
{
  # the module's `package` option is only used by its unit, so the CLI has to be
  # installed separately for `just backup-list` and manual restores
  home.packages = [ pkgs.unstable.restic ];

  services.restic.enable = pkgs.stdenv.isLinux;

  systemd.user.services = pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
    # Exit 3 means some requested data was NOT backed up. Surface it as a failure.
    restic-backups-local.Unit = backupUnit;
    # caps page cache too, which WSL otherwise keeps pinned on the Windows side
    restic-backups-local.Service.MemoryHigh = "2G";
    # the module sets %C, which for a user unit is the bare ~/.cache; %C/restic is where manual runs cache too
    restic-backups-local.Service.Environment = pkgs.lib.mkAfter [ "RESTIC_CACHE_DIR=%C/restic" ];
    restic-check-local = {
      Unit = backupUnit // {
        Description = "Verify the restic repository";
        After = [ "restic-backups-local.service" ];
      };
      Service = {
        Type = "oneshot";
        Environment = [ "RESTIC_CACHE_DIR=%C/restic" ];
        ExecStartPre = "${destinationCheck} write";
        # a prune after every hourly backup cost about as much CPU as the backup itself
        ExecStart = [
          "${pkgs.lib.getExe pkgs.unstable.restic} -r ${repo} --password-file ${passwordFile} --retry-lock 1h check"
          "${pkgs.lib.getExe pkgs.unstable.restic} -r ${repo} --password-file ${passwordFile} --retry-lock 1h forget --prune --host %H --path ${home} ${pkgs.lib.concatStringsSep " " retention}"
        ];
        MemoryHigh = "2G";
      };
    };
    # restore-wsl.cmd falls back to this single file when no restic folder
    # sits next to it, so a new machine needs just the two files
    wsl-backup-archive = {
      Unit = backupUnit // { Description = "Pack the latest restic snapshot into wsl-backup.tar"; };
      Service = {
        Type = "oneshot";
        ExecStartPre = "${destinationCheck} archive";
        ExecStart = pkgs.lib.getExe archiveScript;
        MemoryHigh = "2G";
      };
    };
  };

  systemd.user.timers = pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
    restic-backups-local.Unit = backupTimer;
    restic-check-local = {
      Unit = backupTimer // { Description = "Daily restic repository check"; };
      Timer = {
        # mid-hour, clear of the hourly backup and of the archive's 00:00-00:30 window
        OnCalendar = "*-*-* 00:45:00";
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };
    wsl-backup-archive = {
      Unit = backupTimer // { Description = "Daily wsl-backup.tar refresh"; };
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
      package = homeBackupRestic;
      repository = repo;
      inherit passwordFile;
      initialize = false;
      extraBackupArgs = [ "--exclude-file=/run/user/$UID/restic-backups-local/tier-a-excludes" ];

      paths = [ home ];

      # windows/restore-wsl.cmd rebuilds the distro from this repo, so the repo
      # carries it along with what lives outside $HOME
      backupPrepareCommand = ''
        set -euo pipefail
        ${destinationCheck} write
        tier=${home}/.local/share/restic/exclude-patterns.tier-a
        if [[ -e "$tier" || -L "$tier" ]]; then
          cp "$tier" "$RUNTIME_DIRECTORY/tier-a-excludes"
        else
          : > "$RUNTIME_DIRECTORY/tier-a-excludes"
        fi
        state=${home}/.local/state/wsl-restore
        mkdir -p "$state"
        /usr/bin/pacman -Qqe | sort -u > "$RUNTIME_DIRECTORY/explicit"
        /usr/bin/pacman -Slq | sort -u > "$RUNTIME_DIRECTORY/available"
        comm -12 "$RUNTIME_DIRECTORY/explicit" "$RUNTIME_DIRECTORY/available" > "$state/pacman-native.txt"
        comm -23 "$RUNTIME_DIRECTORY/explicit" "$RUNTIME_DIRECTORY/available" > "$state/pacman-foreign.txt"
        install -m644 ${../windows/restore-wsl.cmd} ${dir}/restore-wsl.cmd
        profile=$(/mnt/c/Windows/System32/cmd.exe /c 'echo %USERPROFILE%' | tr -d '\r')
        [[ -n "$profile" ]]
        profile=$(/usr/bin/wslpath "$profile")
        [[ -d "$profile" ]]
        if [[ -e "$profile/.wslconfig" ]]; then
          install -m644 "$profile/.wslconfig" ${dir}/wslconfig
        else
          : > ${dir}/wslconfig
        fi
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
}
