# Recovering Arch WSL on Windows

**Pick the recovery you need.** The hourly restic snapshot is a selective backup of the Linux home. `windows/restore-wsl.cmd` rebuilds a conventional distro from it. Neither that snapshot, `wsl --export --vhd`, the registered `ext4.vhdx`, nor `original-offline.vhdx` is a backup of this enrolled installation. For the guest, its services, and everything on the two Windows source volumes, make a separate cold host image.

## What must travel together

| Location on the source | What depends on it |
|---|---|
| `D:\WSL\archlinux\ext4.vhdx` | Boot filesystem that attaches the real root; not the real root |
| `D:\WSL\Arch-online-storage\` (entire directory) | Live member files, sparse migration skeleton, layout, generation and recovery tools |
| `%LOCALAPPDATA%\WSL-Recovery\Arch-online-storage\` (entire directory) | Windows service code, slot and bitmap tables, identity, `control.key`, receipts; keep private |
| The filesystem assembled from those three | `/etc`, `/usr/local/libexec`, `/var/lib`, Nix, Docker volumes, uncommitted worktrees, the private dotfiles repo, scout-judge environment and state, and the guest reconnect/reclaim units |
| Windows C: and D: | Sign-in task, Python runtime, `.wslconfig`, Terminal settings, native messaging/Startup helpers, `%USERPROFILE%\Documents\Codex`, `update-control`, `Program Files\Arch WSL Disk Maintenance`, `D:\WSL\compact`, projects such as `D:\hunt-re` and their companion directories |

**Do not run `D:\WSL\fix-wsl-disk.ps1` on the source.** The deployed copy inspected December 2 still shut down WSL and optimized the bootstrap. A checkout update does not replace that deployed script, and the old maintenance task should stay disabled on an enrolled host.

A matched image of C: and D: avoids guessing which app state belongs in a small allowlist. Protect it as credentials: it includes private repos, tokens and the storage control key. Keep the backup disk and its BitLocker recovery key separately. Escrow the **restic password** separately too. Other physical volumes, remote services and cloud-only placeholders are outside this capture; inventory them independently. The Windows image is not a portable login: expect to reauthenticate apps and recreate DPAPI-bound credentials on a fresh account.

## Cold backup, from native Windows PowerShell

1. Use the distro owner's elevated **Windows PowerShell 5.1**, not a shell inside WSL. Copy the repo's `windows/` and `doc/` directories to a normal Windows folder, maintaining the sibling layout, before shutting down. Use a **fresh, separate, fully BitLocker-encrypted NTFS disk**. At the December 2 reading C: and D: held about 1.36 TiB together; leave additional room for critical volumes and backup overhead. Another partition or a VHD on either source disk is not independent media.
2. Run `.\windows\backup-arch-host.ps1 -Target F:` (substitute the external drive). This is preflight only. Record a few stable source checksums (`sha256sum` of valuable project/config files), the normal user, `findmnt -no SOURCE,UUID /`, WSL version and any service-specific integrity checks for the drill. Don't use `control.key` or an account token as a witness.
3. Arrange downtime. Stop CI, Docker workloads and databases cleanly; save terminals and sync the guest. Close clients that would relaunch WSL. **First** `wsl --shutdown` and confirm `wsl --list --running --quiet` shows none. **Only then** disable `Arch online storage` and stop the task in Task Scheduler. Never stop the worker under a mounted `/dev/nbd0`. The legacy `WSL disk health check` must remain disabled. If the host cannot be quiesced, defer the backup.
4. Run `.\windows\backup-arch-host.ps1 -Target F: -Create`. It holds deny-write handles on the bootstrap and the worker/supervisor locks and invokes `wbadmin` for C:, D: and the critical volumes in one VSS backup. It does not stop WSL, change tasks, format disks, or overwrite an existing image. If the check or copy fails, keep the previous independent image. A partial `WindowsImageBackup` or a recovery kit alone is not a backup.
5. After the command returns (including failure), enable and start **Arch online storage** on the source before booting Arch. Leave the owner's restic pause alone. Record the new version from `wbadmin get versions -backupTarget:F:`. Run `wbadmin get items -version:<version> -backupTarget:F:` and verify **both C: and D:** and critical volumes are in that version. Safely disconnect the disk after verification. Rotate disks; never erase the last tested copy to make the next one.

## Restore without replacing the destination Windows installation

Use a fresh Windows installation/account, local NTFS **D:** with room for the restored store and ongoing writes, and a WSL 2 release/kernel compatible with the source (see `arch-recovery\wsl-version.txt`). The enrolled supervisor explicitly requires `D:\WSL\Arch-online-storage`; changing just `store.json` does not relocate it. Use a working copy on the new host, never the only backup. Do not bring a cloned GitLab runner or other network services online alongside production. Isolate the rehearsal network.

1. Unlock the backup disk. In Disk Management attach the **C: and D: volume images from the same backup version read-only**, using spare letters (for example X: = old C:, Y: = old D:). Verify by directory contents, not disk ordering. Do not initialize or format an unrecognized disk. Alternatively use Windows Backup's file recovery from the same version. For a complete replacement of an empty machine, Windows Recovery Environment's **System Image Recovery** can restore the entire host instead: this is destructive to destination disks, retains the old account and registrations, and does **not** need the registration helper below.
2. On a clean destination recover `Y:\WSL\archlinux` and **all** of `Y:\WSL\Arch-online-storage` to `D:\WSL\` and `X:\Users\<old-user>\AppData\Local\WSL-Recovery` to the new owner's `%LOCALAPPDATA%\WSL-Recovery`. Before copying the recovery metadata, create an empty private destination granting only the intended owner, SYSTEM and administrators access. Copy from **elevated Windows PowerShell with backup privilege**: the old account's private ACL can deny the new SID even on a read-only image. Preserve sparse files and hidden files with `robocopy <source-directory> <empty-destination-directory> /B /E /SPARSE:Y /COPY:DAT /DCOPY:DAT /R:0 /W:0`; do not change the image's ACLs. Check `robocopy /?` for sparse support and stop on exit code **8 or higher**. Don't use `/MIR` or merge into an existing store. Check allocated *as well as* logical size and remaining space before boot. Use private destination ACLs for the new owner, SYSTEM and administrators; do not grant Everyone access to the control key.
3. Recover or install Windows x64 Python (source: Python 3.10 with `python.exe` and `pythonw.exe`), WSL and required host tools. Restore/review the source `.wslconfig` **before** starting WSL, including NAT, RAM and D: swap/crash directories. Recover any required Windows-side project files, scripts and app settings from the mounted volumes. Recreate user-specific shortcuts/native hosts for the new account (`just virtual-desktops` for the desktop shortcut). Don't import old SID-bound tasks or HKCU hives, or enable legacy compaction. The original task XML in `arch-recovery` is for reference.
4. As the intended new owner run `.\arch-recovery\restore-arch-enrollment.ps1` from the external kit. It refuses an existing `archlinux` registration or storage task. With the right source set and Python installed, rerun with `-Register` (pass `-Python '<absolute path to python.exe>'` if different). This compares the restored bootstrap, tables, configuration and runtime against the source hashes stored in the kit, then checks the complete member inventory and ext4 identity with the restored worker, imports only the restored bootstrap **in place**, and binds the limited logon task to the current account. It does not start the guest or overwrite an existing registration. If task creation fails after import, **do not unregister**: WSL can delete the bootstrap. Diagnose the task error with the working copy preserved; retry a drill on a fresh destination copy.
5. Start `Arch online storage` with Task Scheduler. Check the worker log under `%LOCALAPPDATA%\WSL-Recovery\Arch-online-storage` before starting Arch. For a bare-metal recovery only: the task was disabled during capture; enable and start the **restored** task before booting Arch.

### Acceptance drill

Run on the isolated destination, not against production:

```powershell
wsl -d archlinux -- id -un
wsl -d archlinux -- findmnt -no SOURCE,FSTYPE,UUID /
wsl -d archlinux -- cat /etc/arch-online-storage-id
wsl -d archlinux -- systemctl is-active arch-online-reconnect.service arch-online-reclaim.timer
```

Expect `seroperson`, an ext4 NBD root with the **source UUID**, matching enrollment identity, and active reconnect and timer. Compare the recorded file checksums, inspect representative uncommitted/private files, check Nix, Docker volume/application data and required guest services offline. Confirm Windows project files open and host integrations point to the new account. Then save a test file, do a cold Windows reboot/sign-in and verify the task starts and that file still matches. Catalog listing and `--check` alone are not an end-to-end recovery test. Keep the previous working machine and independent backup until this drill passes.

## Selective home recovery

Use the restic repository or portable tar plus its matching `restore-wsl.cmd` and escrowed password on a clean host. Run `just backup-status` to check the owner pause and the actual destination for `restic\config` or `wsl-backup.tar` before a disaster; the launcher, `wslconfig`, a timer and an empty directory are not payloads. A local snapshot on D: shares the underlying failure domain with the live store. Move a verified copy off-machine. This mode deliberately does not recover the enrolled storage stack, a complete `/var/lib`, excluded worktrees/build trees, Windows credentials or unrelated Windows projects. Never point it at the live enrolled distro or treat it as a substitute for the cold image.
