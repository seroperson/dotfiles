# Why Arch stalls on disk I/O

**Diagnosis, 2026-12-02:** the working tree lives on ext4, but its block device is `/dev/nbd0`. Reads, writes and flushes pass through a per-user Windows Python storage worker to member files on D:. Under the sampled workload requests queued on that path, stalling unrelated guest programs. Moving projects off `/mnt/d` does not bypass it. This is separate from [shell, Pi and editor startup waits](startup-latency.md).

## Why the disk changed

The original Windows Codex thread is *Troubleshoot WSL startup failure*, `01a20bdf-4435-77b1-8462-0cec1881f1e6`. Its local transcript is `%USERPROFILE%\.codex\sessions\2026\11\24\rollout-2026-11-24T01-45-11-01a20bdf-4435-77b1-8462-0cec1881f1e6.jsonl`; the session continued into November 28 UTC. The handoff is `D:\WSL\WSL-DISK-HANDOFF-2026-11-24.md`. These contain machine-specific history; don't publish the raw transcript.

- On November 24 the old sparse VHDX's NTFS attribute list reached 262,144 bytes with **52.9 GiB free**. ext4 subsequently saw failed writes and aborted its journal. Simply freeing more space was not a fix for that metadata limit.
- On November 26-27 the production root moved to 131,072 members covering up to 8 MiB each. The registered VHDX is now only a bootstrap. The real filesystem depends on the member store, mappings, key and `Arch online storage` task. This avoided the single-file metadata limit at the cost of a user-space I/O path and background reclaim.
- A controlled test of sixteen 4 KiB overwrites in the original worker caused **384 MiB read / 192 MiB written**. Updating already present sectors in place reduced that to **4.7 KiB / 64 KiB**. The baseline trace measured **0.01 ms** mean wait before Linux dispatched writes, then **316 ms** mean and **1,532 ms** p95 until completion. This locates the historical bottleneck downstream of the Linux scheduler. Queue limiting, reclaim pacing and writeback changes helped: in a later, differently loaded trace p95 after dispatch was **21 ms**. This is not a controlled comparison of current worker versions. Receipts: `%USERPROFILE%\Documents\Codex\2026-11-24\i-x20\work\write-trace-{baseline,final}.json`.

## Live mitigation applied December 2, 17:32 UTC

WSL stayed up. A six-second, read-only sample of uncached 4 KiB reads of `/usr/bin/bash` had p95 latency of 176 ms. Concurrent cgroup samples identified changing competitors: one temporary PostgreSQL container dominated one interval, and the Nix daemon dominated another. Both were left running. An interactive cgroup latency target did not improve the trial and was removed.

The Windows worker processes block requests serially. Reducing **only `nr_requests` from 32 to 8** on the enrolled guest's `mq-deadline` queue reduced tail latency under this mixed workload. In two alternating trials (8/32/8 and 32/8/32), p95 at depth 32 was 117, 122 and 117 ms; at depth 8 it was 92, 86 and 65 ms. The first sample after applying the change permanently was 34 ms. The intervals had different competing I/O, so these are interactive latency observations, not a throughput guarantee. The change can reduce bulk throughput. It does not bypass or speed up the backing store itself.

[`windows/guest/arch-storage-queue.sh`](../windows/guest/arch-storage-queue.sh) is the installed `/usr/local/libexec/arch-storage-queue.sh`, invoked by the existing `arch-storage-queue.service` at boot. It checks the live device and enrollment identity. The async depth stayed 4, max request size stayed 1 MiB, and writeback, reclaim, durability and Windows schedules were unchanged. Verify with `cat /sys/class/block/nbd0/queue/{nr_requests,iosched/async_depth,max_sectors_kb}`. Use `python3 windows/guest/measure-root-latency.py` during a comparable build or database workload. This samples at most ten 4 KiB reads per second and does not write a test file.

For rollback on this machine, verify `sha256sum /usr/local/libexec/arch-storage-queue.sh.pre-depth8` is `2a56e5a6cfaefe6128263af56df3413801b0202a463a1a11e28c061be45b6a0e`, restore that file over `/usr/local/libexec/arch-storage-queue.sh` as root, then run it with `sudo /bin/sh /usr/local/libexec/arch-storage-queue.sh`. Do not restart WSL or the worker.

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
