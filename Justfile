# Recipes for managing this dotfiles flake.
# Run `just <recipe>` from anywhere inside the repo.

# list available recipes
default:
    @just --list

# update flake inputs (nixpkgs, home-manager, ...)
update:
    nix flake update

# rebuild + activate the Linux home-manager generation
switch-linux:
    home-manager switch --impure --flake .#seroperson

# rebuild + activate the macOS (Apple Silicon) home-manager generation
switch-osx:
    home-manager switch --impure --flake .#seroperson@darwin

# update flake inputs, then rebuild the Linux generation
update-linux: update switch-linux

# run the hourly restic backup now, in the foreground
backup:
    systemctl --user start --wait restic-backups-local.service
    journalctl --user -u restic-backups-local.service -n 20 --no-pager

# repack the latest snapshot into D:\wsl-backups\wsl-backup.tar now
backup-archive:
    systemctl --user start --wait wsl-backup-archive.service

# list restic snapshots
backup-list:
    restic -r /mnt/d/wsl-backups/restic \
      --password-file ~/.config/restic/password snapshots

# keep Win+Ctrl+Left/Right switching virtual desktops over games: AutoHotkey with UI Access at logon (UAC prompt to install)
virtual-desktops:
    /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w windows/virtual-desktops.ps1)"

# punch freed blocks out of the sparse vhdx to the Windows host (shows D: free before/after)
release-space:
    #!/usr/bin/env bash
    set -euo pipefail
    free_bytes() { df -B1 --output=avail /mnt/d | tail -1; }
    gib() { numfmt --to-unit=Gi --format='%.2f' -- "$1"; }
    before=$(free_bytes)
    echo "D: $(gib "$before") GiB free before trim"
    status=0
    sudo /usr/local/libexec/wsl-trim-guard manual || status=$?
    after=$(free_bytes)
    echo "D: $(gib "$after") GiB free after trim (net change $(gib "$((after-before))") GiB)"
    exit "$status"

# delete stale node_modules and target dirs under ~/Development
sweep-builds:
    sweep-builds

# reopen herdr tabs lost in the last crash that are not open now (--dry-run to preview)
herdr-restore *ARGS:
    python3 herdr/restore-crashed-tabs.py {{ARGS}}

# update flake inputs, then rebuild the macOS generation
update-osx: update switch-osx
