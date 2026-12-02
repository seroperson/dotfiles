# Why Arch stalls on disk I/O

**Diagnosis, 2026-12-02:** the working tree lives on ext4, but its block device is `/dev/nbd0`. Reads, writes and flushes pass through a per-user Windows Python storage worker to member files on D:. Under the sampled workload requests queued on that path, stalling unrelated guest programs. Moving projects off `/mnt/d` does not bypass it. This is separate from [shell, Pi and editor startup waits](startup-latency.md).

## Why the disk changed

The original Windows Codex thread is *Troubleshoot WSL startup failure*, `01a20bdf-4435-77b1-8462-0cec1881f1e6`. Its local transcript is `%USERPROFILE%\.codex\sessions\2026\11\24\rollout-2026-11-24T01-45-11-01a20bdf-4435-77b1-8462-0cec1881f1e6.jsonl`; the session continued into November 28 UTC. The handoff is `D:\WSL\WSL-DISK-HANDOFF-2026-11-24.md`. These contain machine-specific history; don't publish the raw transcript.

- On November 24 the old sparse VHDX's NTFS attribute list reached 262,144 bytes with **52.9 GiB free**. ext4 subsequently saw failed writes and aborted its journal. Simply freeing more space was not a fix for that metadata limit.
- On November 26-27 the production root moved to 131,072 members covering up to 8 MiB each. The registered VHDX is now only a bootstrap. The real filesystem depends on the member store, mappings, key and `Arch online storage` task. This avoided the single-file metadata limit at the cost of a user-space I/O path and background reclaim.
- A controlled test of sixteen 4 KiB overwrites in the original worker caused **384 MiB read / 192 MiB written**. Updating already present sectors in place reduced that to **4.7 KiB / 64 KiB**. The baseline trace measured **0.01 ms** mean wait before Linux dispatched writes, then **316 ms** mean and **1,532 ms** p95 until completion. This locates the historical bottleneck downstream of the Linux scheduler. Queue limiting, reclaim pacing and writeback changes helped: in a later, differently loaded trace p95 after dispatch was **21 ms**. This is not a controlled comparison of current worker versions. Receipts: `%USERPROFILE%\Documents\Codex\2026-11-24\i-x20\work\write-trace-{baseline,final}.json`.

## What still reproduces

At 16:44 UTC on December 2, a two-second sample had 257 reads and 277 writes complete on `nbd0`, averaging **28.8 / 27.2 ms** including queueing. The device was busy 2,000 of 2,000 ms. Full I/O pressure was **28.69% averaged over five minutes**. `vmstat` showed 2-4 blocked tasks, 18-33% I/O wait, 38-49% CPU idle and no swap in/out; about 30 GiB RAM was available. Windows showed an active `wsl_block_service.py --worker`, D: handling about 75-166 MB/s and C: mostly idle. C: and D: had only about 14 and 22 GiB free respectively, despite 290 GiB free inside ext4. No out-of-space event was established in this window.

Repeat **during a stall**, not just after login:

```sh
findmnt -T "$PWD" -o SOURCE,FSTYPE,TARGET
cat /proc/pressure/{io,cpu,memory}
vmstat 1 5
cat /sys/block/nbd0/stat
ps -eo stat,comm,wchan:32 | awk '$1 ~ /^D/'
df -h / /mnt/c /mnt/d
```

Ignore the since-boot first `vmstat` row. Compare deltas in `nbd0/stat` (completed reads/writes, read/write milliseconds and busy milliseconds), PSI and Windows `Get-CimInstance Win32_PerfFormattedData_PerfDisk_PhysicalDisk` over the **same** interval. The live evidence identifies storage contention, not how much of today's latency comes from physical media, serialization, concurrent builds or reclaim. It does not show that the old overwrite bug is still present. The hourly backup was paused, not the source of this sample.

**Next decision:** don't compact the bootstrap, disable discard on the real root, kill the worker, or roll back to the parked image. Keep disposable dependency installs/builds in bounded RAM scratch when appropriate. The earlier 1,306-package CI install measured 60.64 s on disk versus 1.28 s in RAM; that is not a whole-build speedup. For a durable change, first [capture and rehearse recovery](wsl-recovery.md). Compare the same disposable workload at the same concurrency on the enrolled copy and on a conventional WSL disk on a separate adequately sized SSD, measuring p95 and PSI. Only then decide whether to migrate storage or tune the worker further.
