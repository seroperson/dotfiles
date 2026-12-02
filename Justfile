# Recipes for managing this dotfiles flake.
# Run `just <recipe>` from anywhere inside the repo.

# list available recipes
default:
    @just --list

# update flake inputs (nixpkgs, home-manager, ...)
update:
    nix flake update

# every test and self-check that runs on Linux, the gate for any change here
check:
    python3 -m unittest discover -s claude -p 'test_*.py'
    python3 -m unittest discover -s claude/hooks -p 'test_*.py'
    python3 -m unittest discover -s claude/skills/god -p 'test_*.py'
    python3 -m unittest discover -s herdr -p 'test_*.py'
    bun test pi/tests
    bash claude/hooks/no-sleep.sh --test
    bash claude/hooks/no-path-flake.sh --test
    bash claude/hooks/bg-chain-guard.sh --test
    bash claude/hooks/peak-guard.sh --test
    bash claude/hooks/no-browser-screenshot.sh --test
    sh claude/hooks/herdr-tab-name.sh --test
    sh herdr/new-zcode-tab.sh --test
    bash windows/test-wsl-trim-guard.sh
    python3 -B -m unittest discover -s windows/inventory -p 'test_*.py'
    python3 -B nix/backup/test_measure_home.py
    sh zcode/hooks/herdr.sh --test
    claude/skills/god/herd --test

# rebuild + activate the Linux home-manager generation
switch-linux:
    home-manager switch --impure --flake .#seroperson

# rebuild + activate the macOS (Apple Silicon) home-manager generation
switch-osx:
    home-manager switch --impure --flake .#seroperson@darwin

# update flake inputs, then rebuild the Linux generation
update-linux: update switch-linux

# exercise Windows recovery fixtures without mounting an image or starting WSL
check-windows-recovery:
    #!/usr/bin/env bash
    set -euo pipefail
    for test in test-arch-recovery test-recovery-media test-sparse-recovery-copy test-restore-wsl; do
      /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(wslpath -w "$PWD/windows/$test.ps1")"
    done

# measure host image inputs, or count selected home files at idle I/O priority
backup-size mode="host":
    #!/usr/bin/env bash
    set -euo pipefail
    case {{quote(mode)}} in
      host) exec /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(wslpath -w "$PWD/windows/backup-arch-host.ps1")" -Measure ;;
      home)
        command=$(systemctl --user show -P ExecStart restic-backups-local.service)
        [[ $command == *wsl-home-restic* && $command =~ --exclude-file=(/nix/store/[a-z0-9]+-exclude-patterns) ]] || { echo 'Unknown deployed backup policy' >&2; exit 1; }
        files=("${BASH_REMATCH[1]}"); tier=$HOME/.local/share/restic/exclude-patterns.tier-a
        if [[ -f $tier ]]; then files=("$tier" "${files[@]}"); fi
        exec ionice -c3 nice -n19 python3 nix/backup/measure-home.py "$HOME" "${files[@]}" ;;
      *) echo 'Choose host or home' >&2; exit 2 ;;
    esac

# show whether this host has a local recovery payload without starting a backup
backup-status:
    #!/usr/bin/env bash
    set -eu
    if [[ -e ~/.local/state/wsl-backup.paused ]]; then echo 'Owner pause: yes'; else echo 'Owner pause: no'; fi
    letter=$(cat nix/backup/drive-letter); [[ $letter =~ ^[D-Z]$ ]]
    mount=/mnt/${letter,,}
    [[ $(findmnt -n -o SOURCE -M "$mount") == "$letter":\\ ]] || { echo "$letter: is not mounted at $mount"; exit 1; }
    repo=$mount/wsl-backups/restic
    archive=$mount/wsl-backups/wsl-backup.tar
    df -h --output=source,avail,target "$mount"
    if [[ -s ~/.config/restic/destination ]]; then echo 'Destination enrollment present (not verified)'; else echo 'No owner destination enrollment'; fi
    if [[ -s $repo/config ]]; then echo 'Restic repository present'; else echo 'No local restic repository'; fi
    if [[ -s $archive ]]; then echo 'Portable archive present'; else echo 'No portable archive'; fi
    [[ -s $repo/config || -s $archive ]] || { echo 'No local restore payload'; exit 1; }
    echo 'Presence only: check snapshots and rehearse a restore on independent storage'

# run the hourly restic backup now, in the foreground
backup:
    test ! -e "$HOME/.local/state/wsl-backup.paused" || { echo 'Backup is paused by owner' >&2; exit 1; }
    systemctl --user start --wait restic-backups-local.service
    test "$(systemctl --user show -P ConditionResult restic-backups-local.service)" = yes
    journalctl --user -u restic-backups-local.service -n 20 --no-pager

# repack the latest snapshot into wsl-backup.tar on the selected drive now
backup-archive:
    test ! -e "$HOME/.local/state/wsl-backup.paused" || { echo 'Backup is paused by owner' >&2; exit 1; }
    systemctl --user start --wait wsl-backup-archive.service
    test "$(systemctl --user show -P ConditionResult wsl-backup-archive.service)" = yes

# list restic snapshots
backup-list:
    #!/usr/bin/env bash
    set -eu
    letter=$(cat nix/backup/drive-letter); [[ $letter =~ ^[D-Z]$ ]]
    mount=/mnt/${letter,,}
    [[ $(findmnt -n -o SOURCE -M "$mount") == "$letter":\\ ]] || { echo "$letter: is not mounted at $mount"; exit 1; }
    restic --no-lock --no-cache -r "$mount/wsl-backups/restic" \
      --password-file ~/.config/restic/password snapshots

# compare recorded Windows automation with the native files without running them
windows-scripts-status:
    python3 -I -B windows/inventory/check.py

# stage the cold backup entry points so Windows can run them with WSL stopped
backup-host-kit destination:
    #!/usr/bin/env bash
    set -euo pipefail
    dest={{quote(destination)}}
    mkdir -- "$dest"
    files=(windows/{backup-arch-host,recovery-catalog,restore-arch-enrollment,restore-arch-migration,verify-restored-arch}.ps1 windows/Restore-{Arch.cmd,Full-PC.cmd.in} doc/{wsl-recovery,wsl-backup-size}.md)
    for file in "${files[@]}"; do install -Dm644 "$file" "$dest/$file"; cmp "$file" "$dest/$file"; done
    sha256sum /usr/bin/bash /usr/local/libexec/arch-storage-queue.sh /home/seroperson/.dotfiles/flake.lock > "$dest/windows/guest-witnesses.sha256"
    echo "Staged backup tools and guest witnesses, not a backup: $dest"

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
