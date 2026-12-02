"""Compare allowlisted files as bytes; never run, install, or repair them"""
import argparse
import csv
import hashlib
import os
import re
import stat
from pathlib import Path, PurePosixPath, PureWindowsPath

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
MAX_BYTES = 1024 * 1024


def deployed_path(name):
    p = PureWindowsPath(name)
    if not p.is_absolute() or p.drive not in ('C:', 'D:') or '..' in p.parts:
        raise ValueError(f'invalid deployment path: {name}')
    if os.name == 'nt':
        return Path(p)
    return Path('/mnt', p.drive[0].lower(), *p.parts[1:])


def compare(path, size, digest):
    try:
        for part in [*reversed(path.parents), path]:
            info = part.lstat()
            if stat.S_ISLNK(info.st_mode) or getattr(info, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                return 'link/reparse point (not read)'
        if not stat.S_ISREG(info.st_mode):
            return 'not a regular file'
        if info.st_size != size:
            return f'changed size: {info.st_size}, expected {size}'
        with path.open('rb') as stream:
            actual = hashlib.sha256(stream.read(size + 1)).hexdigest()
        return '' if actual == digest else f'changed SHA-256: {actual}'
    except OSError as error:
        return str(error)


def check(repo_only):
    seen, copies = set(), {}
    checks = failures = 0
    with (HERE / 'files.tsv').open(encoding='utf-8', newline='') as manifest:
        for row in csv.DictReader(manifest, delimiter='\t'):
            name, source = row['windows_path'], row['repo_path']
            size, digest = int(row['bytes']), row['sha256']
            if not 0 < size <= MAX_BYTES or not re.fullmatch('[0-9a-f]{64}', digest):
                raise ValueError(f'invalid baseline: {name}')
            live = deployed_path(name)
            if name.casefold() in seen:
                raise ValueError(f'duplicate deployment: {name}')
            seen.add(name.casefold())
            targets = [] if repo_only else [(name, live)]
            if source != '-':
                relative = PurePosixPath(source)
                allowed = relative.parent == PurePosixPath('windows') or relative.is_relative_to('windows/inventory/sources')
                if not allowed or '..' in relative.parts or '\\' in source or ':' in source:
                    raise ValueError(f'invalid source: {source}')
                if relative.is_relative_to('windows/inventory/sources/history') and relative.suffix != '.source':
                    raise ValueError(f'historical reference must end in .source: {source}')
                if source not in copies:
                    copies[source] = size, digest
                    targets.append((source, REPO / source))
                elif copies[source] != (size, digest):
                    raise ValueError(f'inconsistent baseline: {source}')
            for label, path in targets:
                checks += 1
                problem = compare(path, size, digest)
                if problem:
                    failures += 1
                    print(f'{label}: {problem}')
    if not seen or not copies:
        raise ValueError('empty inventory')
    scope = 'repository only' if repo_only else 'repository + deployment'
    print(f'{scope}: {checks - failures}/{checks} byte baselines match ({len(seen)} Windows paths, {len(copies)} repository files)')
    return int(bool(failures))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo-only', action='store_true', help='check repository copies without opening Windows files')
    raise SystemExit(check(parser.parse_args().repo_only))
