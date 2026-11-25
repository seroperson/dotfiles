{ config, pkgs, dotfilesDirectory, ... }:
{
  home.packages = pkgs.lib.optionals pkgs.stdenv.isLinux [ pkgs.earlyoom ];

  # run from the checkout, not the store, since it reads the untracked private/ next to it; sudo is NOPASSWD here
  home.activation.wslSystem = pkgs.lib.mkIf (pkgs.stdenv.isLinux && dotfilesDirectory != "") (
    config.lib.dag.entryAfter [ "installPackages" "linkGeneration" ] ''
      if [ -d /run/WSL ]; then
        run /usr/bin/sudo -n /usr/bin/bash ${dotfilesDirectory}/windows/wsl-system.sh ${pkgs.earlyoom}/bin/earlyoom || {
          errorEcho "windows/wsl-system.sh failed, the root-owned WSL settings were not applied"
          exit 1
        }
      fi
    ''
  );

  # the elevated scheduled task runs the copies on D:, so the check still works while WSL is stopped
  home.activation.wslDiskHealth = pkgs.lib.mkIf pkgs.stdenv.isLinux (
    config.lib.dag.entryAfter [ "writeBoundary" ] ''
      win=/mnt/c/Windows/System32
      if [ -x $win/schtasks.exe ] && [ -d /mnt/d/WSL ]; then
        wslDiskChanged=
        wslDiskCopy() {
          if ! ${pkgs.diffutils}/bin/cmp -s "$1" "/mnt/d/WSL/$2"; then
            run install -m644 "$1" "/mnt/d/WSL/$2"
            wslDiskChanged=1
          fi
        }
        wslDiskCopy ${../windows/check-wsl-disk.ps1} check-wsl-disk.ps1
        wslDiskCopy ${../windows/fix-wsl-disk.ps1} fix-wsl-disk.ps1
        # Windows tools warn when started from a Linux working directory
        cd /mnt/d/WSL
        if ! $win/schtasks.exe /Query /TN 'WSL disk health check' >/dev/null 2>&1; then
          echo "WSL disk health check: the task is missing, accept the UAC prompt on Windows to register it"
          run $win/WindowsPowerShell/v1.0/powershell.exe -NoProfile -ExecutionPolicy Bypass -File 'D:\WSL\check-wsl-disk.ps1' -Install
        elif [ -n "$wslDiskChanged" ]; then
          # the activation has no admin rights, the task's elevated run re-registers a changed definition
          run $win/schtasks.exe /Run /TN 'WSL disk health check' >/dev/null
        fi
        cd - >/dev/null
      fi
    ''
  );

  # WSL reads .wslconfig from the Windows profile, where a symlink into the
  # nix store means nothing, so it is copied instead
  home.activation.wslconfig = pkgs.lib.mkIf pkgs.stdenv.isLinux (
    config.lib.dag.entryAfter [ "writeBoundary" ] ''
      cmd=/mnt/c/Windows/System32/cmd.exe
      if [ -x $cmd ] && profile=$($cmd /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r') && [ -n "$profile" ]; then
        dest="$(/usr/bin/wslpath "$profile")/.wslconfig"
        # WSL creates swapFile but not its folder, and boots without swap if it is missing
        run mkdir -p /mnt/d/WSL
        if ! ${pkgs.diffutils}/bin/cmp -s ${../windows/wslconfig} "$dest"; then
          run install -m644 ${../windows/wslconfig} "$dest"
          echo "wslconfig: $dest updated, run 'wsl --shutdown' from Windows to apply it"
        fi
      fi
    ''
  );
}
