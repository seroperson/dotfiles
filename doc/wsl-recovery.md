# Recovering Arch WSL on Windows

**Pick the recovery you need.** The hourly restic snapshot is a selective backup of the Linux home. `windows/restore-wsl.cmd` rebuilds a conventional distro from it. Neither that snapshot, `wsl --export --vhd`, the registered `ext4.vhdx`, nor `original-offline.vhdx` is a backup of this enrolled installation. For the guest, its services, and everything on the two Windows source volumes, make a separate cold host image.

For Windows automation paths, archived legacy sources, and read-only source drift checks, see the [Windows automation inventory](../windows/inventory/README.md). Its source copies are not a backup of the enrolled store.

## Which launcher to use

A **completed, catalog-checked cold backup** publishes these two launchers in `arch-recovery` on the encrypted external disk. Staging tools on D: does not create an image. Never run a restore drill on the source or on the only copy of a backup.

| Destination | Entry point | Outcome |
|---|---|---|
| Replace the whole PC, including Windows apps, accounts, registry, tasks and data | Boot compatible Windows Recovery Environment (WinRE), unlock the external disk, then run `F:\arch-recovery\Restore-Full-PC.cmd` from the recovery command prompt, substituting its **current** drive letter | Native bare-metal recovery of the pinned version with **all volumes**, including D:. The launcher shows the catalog and disks and retains confirmation before erasure. It cannot merge with an existing Windows installation. |
| Keep a fresh Windows installation and migrate this WSL | Sign in to the intended new account on an isolated machine, unlock the external disk and double-click `arch-recovery\Restore-Arch.cmd` | Elevates as the same account, mounts the matched images read-only, copies Arch and its Windows dependencies, registers/starts the worker and verifies guest UUID, user and services. Aborts on occupied destinations; never unregisters or removes a distro. |
| Only recover selected Linux home files | `restore-wsl.cmd` beside a **restic** repository or archive | Fresh conventional Arch, not this Windows host or its enrolled root |

The drive must be trusted and unlocked by the owner. A new Windows installation may require WSL installation/reboot and the recorded compatible WSL release; rerun the **same** launcher afterward. Basic disk layout, BitLocker unlock, elevation, destructive confirmation, drivers and hardware-bound sign-ins are not bypassed. `wbadmin start sysrecovery` belongs in the recovery console, not an elevated ordinary Windows terminal. It cannot positively select replacement disks by name. Disconnect unrelated disks, identify the remaining disks by identity and size, and **stop** if the destination is ambiguous or its layout is incompatible. The launcher deliberately does not request unattended repartitioning. See [Microsoft's command contract](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/wbadmin-start-sysrecovery).

## What must travel together

| Location on the source | What depends on it |
|---|---|
| `D:\WSL\archlinux\ext4.vhdx` | Boot filesystem that attaches the real root; not the real root |
| `D:\WSL\Arch-online-storage\` (entire directory) | Live member files, sparse migration skeleton, layout, generation and recovery tools |
| `%LOCALAPPDATA%\WSL-Recovery\Arch-online-storage\` (entire directory) | Windows service code, slot and bitmap tables, identity, `control.key`, receipts; keep private |
| The filesystem assembled from those three | `/etc`, `/usr/local/libexec`, `/var/lib`, Nix, Docker volumes, uncommitted worktrees, the private dotfiles repo, scout-judge environment and state, and the guest reconnect/reclaim units |
| Windows C: and D: | Sign-in task, Python runtime, `.wslconfig`, Terminal settings, native messaging/Startup helpers, `%USERPROFILE%\Documents\Codex`, `update-control`, `Program Files\Arch WSL Disk Maintenance`, `D:\WSL\compact`, projects such as `D:\hunt-re` and their companion directories |

Keep the legacy `WSL disk health check` task disabled on the enrolled host. The guarded copies of `D:\WSL\fix-wsl-disk.ps1` and `check-wsl-disk.ps1` were installed alongside `wsl-disk-layout.ps1` on December 2; the layout probe returned `enrolled` without stopping WSL. Do not use old copies of the fixer for recovery: they shut down WSL to optimize what is now only a bootstrap disk.

A matched image of C: and D: avoids guessing which app state belongs in a small allowlist. Protect it as credentials: it includes private repos, tokens and the storage control key. Keep the backup disk and its BitLocker recovery key separately. Escrow the **restic password** separately too. Other physical volumes, remote services and cloud-only placeholders are outside this capture; inventory them independently. The Windows image is not a portable login: expect to reauthenticate apps and recreate DPAPI-bound credentials on a fresh account.

## Cold backup, from native Windows PowerShell

1. Use the distro owner's elevated **Windows PowerShell 5.1**, not a shell inside WSL. Use the staged `D:\wsl-backups\cold-kit` or stage the current scripts, templates and guide with `just backup-host-kit <new-folder>` before shutting down WSL. From the still-running source, run `sha256sum --check /mnt/d/wsl-backups/cold-kit/windows/guest-witnesses.sha256` (adjust the kit path). Restage if Bash, the deployed guest queue script or `~/.dotfiles/flake.lock` changed; those are checked on the recovered machine. Open PowerShell **in the staged folder**. This is runnable tooling, not a recovery payload. Use a **fresh, separate, fully BitLocker-encrypted NTFS disk**. Run `.\windows\backup-arch-host.ps1 -Measure` without a target to see current C:/D: usage and the planning budget. Allow for boot/recovery partitions and headroom; see [measurements](wsl-backup-size.md). Another partition or a VHD on either source disk is not independent media.
2. Run `.\windows\backup-arch-host.ps1 -Target F:` (substitute the external drive). This is preflight only. Record a few stable source checksums (`sha256sum` of valuable project/config files), the normal user, `findmnt -no SOURCE,UUID /`, WSL version and any service-specific integrity checks for the drill. Don't use `control.key` or an account token as a witness.
3. Arrange downtime. Stop CI, Docker workloads and databases cleanly; save terminals and sync the guest. Close clients that would relaunch WSL. **First** `wsl --shutdown` and confirm `wsl --list --running --quiet` shows none. **Only then** stop `Arch online storage` in Task Scheduler. Leave its owner logon trigger **enabled** and the task in **Ready** state; otherwise the restored PC would not bring up its storage worker at sign-in. Do not sign out or restart WSL during capture. Never stop the worker under a mounted `/dev/nbd0`. The legacy `WSL disk health check` must remain disabled. If the host cannot be quiesced, defer the backup.
4. Run `.\windows\backup-arch-host.ps1 -Target F: -Create`. It holds deny-write handles on the bootstrap and the worker/supervisor locks and invokes `wbadmin` for C:, D: and the critical volumes in one VSS backup. It does not stop WSL, change tasks, format disks, or overwrite an existing image. If the check or copy fails, keep the previous independent image. A partial `WindowsImageBackup` or a recovery kit alone is not a backup.
5. After the command returns (including failure), start the still-enabled **Arch online storage** task on the source before booting Arch. Leave the owner's restic pause alone. The kit is published only after backup success and catalog verification of the source C:, D: and active EFI identities. `arch-recovery\image-set.json` records the selected version, images, capacity and measured target free-space change. Keep the entire disk layout together, including `arch-recovery-media.id`; the kit ID is portable across WinRE drive-letter or mount-manager changes, not a substitute for trusted media. An ambiguous or unfamiliar catalog fails closed. Never treat an `.incomplete` directory as a recovery kit. Safely disconnect the disk; rotate media rather than erasing the last tested backup.

## Windows migration coverage and manual fallback

`Restore-Arch.cmd` automates the fresh-host path below. It requires NTFS D: with 4 KiB clusters and room for the source D: used-space estimate plus 24 GiB; this is deliberately conservative. C: needs room for the measured Windows components plus 5 GiB. Source and destination disk letters need not match the backup **media** letter. It restores `D:\WSL`, the old owner's private `WSL-Recovery` tree under the new owner, `.wslconfig` and Python 3.10. It restores the captured optional integrations: AutoHotkey, the virtual-desktops script/DLL and its new user's Startup shortcut, update-control scripts, Desktop launchers, Windows Terminal settings and the native bridge BAT. Arch is booted only after the new worker reports ready; the copied log is retained separately so an old readiness line cannot pass. It does not run policy scripts, re-enable legacy maintenance, import another user's registry/DPAPI credentials, install every Windows app, or copy unrelated D: projects. **Use full-PC recovery for those volumes and Windows state.** If a copy fails, preserve the log and inspect the partial destination; the launcher never deletes it or silently resumes over it.

The following manual path is for diagnostics or older media without a published launcher:

Use a fresh Windows installation/account, local NTFS **D:** with room for the restored store and ongoing writes, and a WSL 2 release/kernel compatible with the source (see `arch-recovery\wsl-version.txt`). The enrolled supervisor explicitly requires `D:\WSL\Arch-online-storage`; changing just `store.json` does not relocate it. Use a working copy on the new host, never the only backup. Do not bring a cloned GitLab runner or other network services online alongside production. Isolate the rehearsal network.

1. Unlock the backup disk. In Disk Management attach the **C: and D: volume images from the same backup version read-only**, using spare letters (for example X: = old C:, Y: = old D:). Verify by directory contents, not disk ordering. Do not initialize or format an unrecognized disk. Alternatively use Windows Backup's file recovery from the same version. For a complete replacement of an empty machine, use the WinRE launcher above. It retains the original Windows account and registrations; do **not** run the fresh-host registration helper after a bare-metal restore.
2. On a clean destination recover `Y:\WSL\archlinux` and **all** of `Y:\WSL\Arch-online-storage` to `D:\WSL\` and `X:\Users\<old-user>\AppData\Local\WSL-Recovery` to the new owner's `%LOCALAPPDATA%\WSL-Recovery`. Before copying the recovery metadata, create an empty private destination granting only the intended owner, SYSTEM and administrators access. Copy from **elevated Windows PowerShell with backup privilege**: the old account's private ACL can deny the new SID even on a read-only image. Preserve sparse files and hidden files with `robocopy <source-directory> <empty-destination-directory> /B /E /SPARSE:Y /COPY:DAT /DCOPY:DAT /R:0 /W:0`; do not change the image's ACLs. Check `robocopy /?` for sparse support and stop on exit code **8 or higher**. Don't use `/MIR` or merge into an existing store. Check allocated *as well as* logical size and remaining space before boot. Use private destination ACLs for the new owner, SYSTEM and administrators; do not grant Everyone access to the control key.
3. Recover or install Windows x64 Python (source: Python 3.10 with `python.exe` and `pythonw.exe`), WSL and required host tools. Restore/review the source `.wslconfig` **before** starting WSL, including NAT, RAM and D: swap/crash directories. Recover any required Windows-side project files, scripts and app settings from the mounted volumes. Recreate user-specific shortcuts/native hosts for the new account (`just virtual-desktops` for the desktop shortcut). Don't import old SID-bound tasks or HKCU hives, or enable legacy compaction. The original task XML in `arch-recovery` is for reference.
4. As the intended new owner run `.\arch-recovery\restore-arch-enrollment.ps1` from the external kit. It refuses an existing `archlinux` registration or storage task. With the right source set and Python installed, rerun with `-Register` (pass `-Python '<absolute path to python.exe>'` if different). This compares the restored bootstrap, tables, configuration and runtime against the source hashes stored in the kit, then checks the complete member inventory and ext4 identity with the restored worker, imports only the restored bootstrap **in place**, and binds the limited logon task to the current account. It does not start the guest or overwrite an existing registration. If task creation fails after import, **do not unregister**: WSL can delete the bootstrap. Diagnose the task error with the working copy preserved; retry a drill on a fresh destination copy.
5. Start `Arch online storage` with Task Scheduler. Check the worker log under `%LOCALAPPDATA%\WSL-Recovery\Arch-online-storage` before starting Arch. For new bare-metal images, the restored logon trigger should already start the worker on sign-in. On older images captured with the task disabled, verify the restored D: and enable and start the **restored** task before booting Arch.

### Acceptance drill

`just check-windows-recovery` exercises the native Windows fixtures: catalog pinning, refusal paths, publication, read-only attachment ownership, checklist ordering and sparse copying. On the source PC a 33,554,433-byte disposable file survived native `robocopy /SPARSE:Y` with its hash intact and 131,072 allocated bytes. The check ran as the normal Windows user, not with `/B` backup privilege. The post-restore verifier also passed against the **running source** as a calibration. Neither test claimed to boot a restored system.

First rehearse on a disposable UEFI Windows VM with distinct system/data disks, a separate backup disk, and known files on C: and D:. Test both a wrong version and missing data volume; neither may start recovery. Then restore to blank compatible replacement disks, remove the media and boot from the recovered EFI volume. Verify Windows sign-in, an installed application, the Startup shortcut, both volume witnesses, scheduled task state and a second cold boot. Catalog checks, native sparse-file tests and mocked orchestration tests are not this drill. Run `arch-recovery\verify-restored-arch.ps1` as the restored Windows owner after cold sign-in. It checks the Windows metadata and `.wslconfig` hashes, running storage task, Arch UUID, identity, services and three source file checksums. The fresh-host launcher also runs it before reporting success. For manual inspection on the isolated destination:

```powershell
wsl -d archlinux -- id -un
wsl -d archlinux -- findmnt -no SOURCE,FSTYPE,UUID /
wsl -d archlinux -- cat /etc/arch-online-storage-id
wsl -d archlinux -- systemctl is-active arch-online-reconnect.service arch-online-reclaim.timer
```

Expect `seroperson`, an ext4 NBD root with the **source UUID**, matching enrollment identity, and active reconnect and timer. Compare the recorded file checksums, inspect representative uncommitted/private files, check Nix, Docker volume/application data and required guest services offline. Confirm Windows project files open and host integrations point to the new account. Then save a test file, do a cold Windows reboot/sign-in and verify the task starts and that file still matches. Catalog listing and `--check` alone are not an end-to-end recovery test. Keep the previous working machine and independent backup until this drill passes.

## Selective home recovery

Use the restic repository or portable tar plus the current `restore-wsl.cmd` and escrowed password in a clean Windows account with no registered distros. Start the updated launcher, not an old copy left on D:. It creates `archlinux-home-recovery`, verifies the home restore and builds Home Manager without activating the restored checkout. On new media accept the newest `wsl-home-complete` snapshot; on old media explicitly review and enter the full snapshot ID. Review any activation hooks before running the printed activation command. Before installation the launcher budgets 8 GiB for setup plus the archive length if unpacking. Before restoring the home it pins the chosen snapshot, reads its `restic stats --mode restore-size`, and requires that size plus 5% and 4 GiB on **both** guest ext4 and the Windows install volume. Allow additional room for subsequent Nix builds; the preflight is not a reservation. Run `just backup-status` to check the owner pause and the actual destination for `restic\config` or `wsl-backup.tar` before a disaster; the launcher, `wslconfig`, a timer and an empty directory are not payloads. A local snapshot on D: shares the underlying failure domain with the live store. Move a verified copy off-machine. This mode deliberately does not recover the enrolled storage stack, a complete `/var/lib`, excluded worktrees/build trees, Windows credentials or unrelated Windows projects. Never point it at the live enrolled distro or treat it as a substitute for the cold image.

### Provisioning the incremental jobs

**Deployment is not permission to back up.** Keep `~/.local/state/wsl-backup.paused` in place. `just backup-status` reports presence, not recoverability. An empty path is not permission to initialize D:. The single selection is `nix/backup/drive-letter` (one uppercase D–Z). The default **D is not independent** on this host. For example, only after identifying a separate sufficiently large physical Windows volume mounted as F:, set `printf 'F\n' > nix/backup/drive-letter` in the checkout, review and commit that choice, then generate/deploy the units below. Keep the deployed units and checkout used for `just` in sync. Never repoint `/mnt/d` or a subdirectory via a symlink/bind mount. There is no drive search or fallback. Backup preparation publishes the launcher next to the repo/archive on the selected volume; restore uses the payload next to the launcher, not a fixed drive letter.

#### Unit-only rollout, while paused

From a reviewed checkout, an owner can stage just the six backup unit fragments. No Home Manager activation, Windows script installation, timer activation or restic command is involved. In Bash, from the repo root:

```bash
set -euo pipefail
umask 077
stage=$(mktemp -d "$HOME/.local/state/restic-units.XXXXXXXX")
nix --extra-experimental-features 'nix-command flakes' build --offline --impure \
  -f nix/backup/units.nix --out-link "$stage/units"
systemd-analyze --user verify "$stage"/units/*
printf 'Save rollout directory: %s\n' "$stage"
```

`units` is a Nix GC root. Keep the directory and current HM generation for rollback. Inspect **all six files** and existing drop-ins (`systemctl --user cat`). The bundle selects the unit files from the same impure `homeConfigurations.seroperson` used for a normal switch, including private backup exclusions; it does not build or activate the whole home. Compare the generated excludes with the intended policy. Stop for unknown overrides, queued backup jobs (`systemctl --user list-jobs`) or active units.

Only with approval to replace the six fragments, in the **same Bash shell** on the inspected host:

```bash
units=({restic-backups-local,restic-check-local,wsl-backup-archive}.{service,timer})
live=$HOME/.config/systemd/user
pause=$HOME/.local/state/wsl-backup.paused
legacy=$live/restic-backups-local.service.d/95-tier-a-excludes.conf
test -f "$pause" || exit 1
if [[ -e $legacy ]]; then
  printf '%s  %s\n' 78e37106d2c4870df0eb4b3dcaf361647b92826259aff9b1b7964806d6b06ea9 "$legacy" | sha256sum -c -
fi
mkdir "$stage/before"
for u in "${units[@]}"; do
  test "$(systemctl --user show -P ActiveState "$u")" = inactive
  test -L "$live/$u" && test -f "$stage/units/$u" || exit 1
  cp -P -- "$live/$u" "$stage/before/$u"
done
for u in "${units[@]}"; do ln -sfnT "$stage/units/$u" "$live/$u"; done
if [[ -e $legacy ]]; then mv -T "$legacy" "$stage/before/95-tier-a-excludes.conf"; fi
systemctl --user daemon-reload
for u in "${units[@]}"; do
  test "$(readlink -e "$(systemctl --user show -P FragmentPath "$u")")" = "$(readlink -e "$stage/units/$u")"
  test "$(systemctl --user show -P ActiveState "$u")" = inactive
  systemctl --user cat "$u"
done
test -f "$pause"
```

Review the effective backup `ExecStart` (wrapper, **both** exclude files), no `SuccessExitStatus=3`, guarded pre/start commands and pause conditions. `~/.local/share/restic/exclude-patterns.tier-a` is the optional patterns file. Do **not** enable, start, restart or unpause anything to test this rollout. If verification fails, leave the marker in place. For a **full rollback** to the preceding paused configuration, use the saved paths:

```bash
test -f "$pause"
for u in "${units[@]}"; do ln -sfnT "$(readlink "$stage/before/$u")" "$live/$u"; done
if [[ -e $stage/before/95-tier-a-excludes.conf ]]; then
  mv -T "$stage/before/95-tier-a-excludes.conf" "$legacy"
fi
systemctl --user daemon-reload
```

To return to normal Home Manager management instead, restore the six original HM links while paused, leave the obsolete `95-tier-a-excludes.conf` retired, then perform the reviewed normal switch. On this machine the original HM links and retired override are in `~/.local/state/restic-units.Z69CMXLY/before`.

#### Destination enrollment, separate owner decision

1. On the intended, quiescent, adequately sized medium, run `letter=$(cat nix/backup/drive-letter); mount=/mnt/${letter,,}` in Bash. Check `findmnt -M "$mount"` shows the selected Windows drive root on `9p`/`drvfs`. From Windows PowerShell compare `Get-Partition -DriveLetter F | Get-Disk` (substitute the actual letter) against the C: **and** D: disks; independent media must not be either physical disk, a VHD backed by them, or a mapped alias. Read its volume GUID with `mountvol F:\ /L`. For an **existing** repository, recover the escrowed password into `~/.config/restic/password` (0600); never regenerate it or initialize over the repository. For a deliberately **new** repository only, provision/escrow a unique password and authorize `restic -r "$mount/wsl-backups/restic" --password-file ~/.config/restic/password init` separately. Do not initialize or run a first backup on a nearly full source drive.
2. On the trusted repository these are read-only checks. Use `--no-lock` only with a **quiescent** repository. This also works at low space, without unpausing or running the daily service (which can forget and prune).

   ```bash
   r=(restic --no-cache --no-lock -r "$mount/wsl-backups/restic" --password-file "$HOME/.config/restic/password")
   "${r[@]}" cat config | jq -er '.id'
   "${r[@]}" snapshots
   "${r[@]}" check
   ```

3. Compare the authenticated repository ID to an independent trusted record (record it at new initialization). In `~/.config/restic/destination` put **one line**: `VOLUME-GUID REPOSITORY-ID WRITE-GIB` separated by single spaces (GUID in lowercase without braces, full 64 lowercase hex ID, positive integer GiB). Pin the GUID observed during independent media verification, not just a drive letter. Do not automatically re-pin on mismatch. Set the budget from an upper estimate of the initial included data **before the first run**, or the next changes/repack on a seeded repo, plus overhead and overlapping writes. Do not assume compression/deduplication saves space. Use an inventory or a separately authorized restic `backup --dry-run --no-cache --no-lock` with the same paths and exclusions; the latter walks the source, so schedule it deliberately. No measurements or suitable media means **stay paused**.
4. All three writers require the configured budget **in addition to** a 24 GiB host reserve on D: or 1 GiB margin on a separately selected volume. Archive staging requires at least twice the apparent repository size plus 1 GiB above the reserve (conservative; the previous tar stays in place until publication). These checks admit work; they do not reserve blocks, enforce quotas or predict concurrent growth. Reassess after large changes and before reducing a budget. A local snapshot or tar still needs a separately verified independent copy.
5. Only at a later, explicitly authorized time, test one backup, confirm its `wsl-home-complete` snapshot, and verify a sample restore to a fresh directory before relying on the schedule. Once the sample restore passes, start the three already-enabled timers with `systemctl --user start restic-backups-local.timer restic-check-local.timer wsl-backup-archive.timer` and check their next runs with `systemctl --user list-timers`. Removing the pause alone does not start an inactive timer. Never infer success from an enabled timer. A restored guest must not blindly reuse source enrollment or older restored units. The fresh-distro launcher sets a second root-owned hold (`/etc/wsl-backup-recovery.paused`) so source files cannot re-enable jobs during recovery.
