{ config, pkgs, ... }:
{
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
