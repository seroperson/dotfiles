#!/usr/bin/env python3
import math
import mmap
import os
import random
import statistics
import time
from pathlib import Path


def full_stall_us():
    for row in Path('/proc/pressure/io').read_text().splitlines():
        if row.startswith('full '):
            return int(row.rsplit('total=', 1)[1])
    raise RuntimeError('Full I/O pressure is unavailable')


def main():
    rng = random.Random(1)
    samples = []
    fd = os.open('/usr/bin/bash', os.O_RDONLY | os.O_DIRECT)
    try:
        stat = os.fstat(fd)
        if stat.st_dev != os.stat('/').st_dev or stat.st_size < 4096:
            raise RuntimeError('/usr/bin/bash must be a resident file on the root filesystem')
        with mmap.mmap(-1, 4096) as block:
            initial = full_stall_us()
            start = time.monotonic()
            while time.monotonic() - start < 6:
                offset = 4096 * rng.randrange(stat.st_size // 4096)
                before = time.monotonic()
                if os.preadv(fd, [block], offset) != len(block):
                    raise OSError('Short direct read')
                samples.append(1000 * (time.monotonic() - before))
                time.sleep(0.1)
            pressure = (full_stall_us() - initial) / (time.monotonic() - start) / 10000
    finally:
        os.close(fd)
    p95 = sorted(samples)[math.ceil(0.95 * len(samples)) - 1]
    print(f'4 KiB direct reads: n={len(samples)}, p50={statistics.median(samples):.1f} ms, '
          f'p95={p95:.1f} ms, max={max(samples):.1f} ms; full I/O pressure={pressure:.1f}%')


if __name__ == '__main__':
    main()
