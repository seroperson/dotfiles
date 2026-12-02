# How much space to allocate for recovery

**One full-PC image: use a fresh, independent 2 TB NTFS disk or larger.** On December 2, 2026, the measured source allocation was about **1.357 TiB** including boot/recovery data. The backup preflight's capacity budget is about **1.57 TB (1.43 TiB) free**, not a predicted compression ratio. This is for one image, not several retained versions. Unlock and protect the disk with BitLocker and escrow the key elsewhere.

| Source on this machine | Occupied bytes | GiB |
|---|---:|---:|
| C: Windows filesystem | 495,805,231,104 | 461.755 |
| D: data filesystem, including the WSL member store | 995,274,371,072 | 926.921 |
| Active system EFI filesystem | 77,799,424 | 0.072 |
| Windows recovery filesystem | 857,268,224 | 0.798 |
| **Sum of these measurements** | **1,492,014,669,824** | **1,389.547** |

The other disk has a non-system EFI partition with 263,827,456 bytes used; this is not a claim that `-allCritical` selects it. The two 16 MiB Microsoft Reserved partitions do not contain filesystems. Measurements used Windows `Get-Disk`/`Get-Partition` and `Win32_Volume` capacity minus free space, joined by volume identity. **Do not add the guest's 667 GiB**: the backing files are already in D:. Logical file lengths are particularly misleading for sparse members and the parked migration VHDX.

`just backup-size host` (or native PowerShell `backup-arch-host.ps1 -Measure`) remeasures without a target, privilege escalation, backup, or shutdown. It budgets current C:+D: occupied bytes, **capacity** of the active EFI and recovery partitions, and 5% headroom. That margin is policy, not a guarantee; VSS selection, changed blocks, exclusions and filesystem overhead affect the resulting image. Also leave headroom for VSS on the source. On successful capture the kit's `image-set.json` records `targetUsedDeltaBytes`: the measured change in free space on the dedicated target during backup, not a sum of VHDX lengths. Restore target partition sizes and layout are separate constraints.

## Selective restic home backup

The December 2 scan (20:35–20:56 UTC) finished with **7,623,304 selected regular-file paths**, **364,193,924,331 bytes (339.18 GiB)** in total and **256,527,326,047 bytes (238.91 GiB)** counting each hard-linked inode once. The traversal reported zero errors. This measures what is present now, not the space required for future changes or a guarantee of compressibility.

`just backup-size home` walks metadata only, at idle I/O priority. It uses the **deployed** service's base exclude file and the local Tier A patterns, does not follow symlinks, and counts both regular-file pathname bytes and bytes counting each hard-linked inode once. A live scan is not a quiescent snapshot. It can take tens of minutes on this NBD root and a successful stat does not establish file readability. This is an input estimate, not restic repository size: sparse contents, metadata, deduplication, compression, change rate and retention still matter. An old journal record of 115.663 GiB on November 22 predates the current data and exclusion rules.

Archive staging is additional to a seeded repository, the previous tar and the destination reserve. The configured guard requires at least twice the apparent repository size plus 1 GiB for staging above that reserve. There is no real repository or cold image on the configured D: destination from which to measure compressed output. Use a separately verified disk and a sample restore before relying on either mode.
