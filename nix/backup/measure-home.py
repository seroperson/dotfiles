#!/usr/bin/env python3
import argparse
from itertools import groupby
import json
from pathlib import Path
import re
import subprocess
import tempfile


def regex(pattern):
    if not pattern.startswith('/') or any(c in pattern for c in '?[\\$'):
        raise ValueError('Only absolute paths, *, and **/ are supported')
    result = ''
    for token in re.split(r'(\*\*/|\*)', pattern):
        result += {'**/': '([^/]+/)*', '*': '[^/]*'}.get(token, re.escape(token))
    return result


def count(home, patterns):
    rules = ['-false']
    patterns = list(dict.fromkeys(reversed(patterns)))[::-1]
    for negate, group in groupby(patterns, lambda p: p.startswith('!')):
        expr = '|'.join(regex(p[1:] if negate else p) for p in group)
        rules = ['(', *rules, *(['-a', '!'] if negate else ['-o']), '-regex', expr, ')']
    args = ['find', str(home), '-regextype', 'posix-extended', '-ignore_readdir_race', *rules, '-prune', '-o']
    args += ['-type', 'f', '-printf', '%s %n %D %i\n']
    files = total = unique = 0
    links = set()
    with tempfile.TemporaryFile() as errors, subprocess.Popen(args, stdout=subprocess.PIPE, stderr=errors) as proc:
        for row in proc.stdout:
            size, nlink, dev, ino = map(int, row.split())
            files += 1
            total += size
            if nlink == 1 or (dev, ino) not in links:
                unique += size
            if nlink > 1:
                links.add((dev, ino))
        rc = proc.wait()
        errors.seek(0)
        return dict(files=files, pathname_bytes=total, distinct_inode_bytes=unique,
                    traversal_errors=sum(1 for _ in errors), exhausted_without_error=rc == 0)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Count selected regular-file bytes without reading payloads')
    parser.add_argument('home', type=Path)
    parser.add_argument('exclude_files', type=Path, nargs='+')
    args = parser.parse_args()
    patterns = [p for f in args.exclude_files for p in f.read_text().splitlines() if p and not p.startswith('#')]
    result = count(args.home.resolve(), patterns)
    print(json.dumps(result))
    raise SystemExit(not result['exhausted_without_error'])
