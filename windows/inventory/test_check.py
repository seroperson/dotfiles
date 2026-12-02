import csv
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from check import HERE, REPO, compare


class InventoryCheckTest(unittest.TestCase):
    def test_repository_baselines(self):
        subprocess.run([sys.executable, '-I', '-B', str(HERE / 'check.py'), '--repo-only'], check=True)
        with (HERE / 'files.tsv').open(encoding='utf-8', newline='') as manifest:
            mapped = {r['repo_path'] for r in csv.DictReader(manifest, delimiter='\t') if r['repo_path'].startswith('windows/inventory/sources/')}
        actual = {p.relative_to(REPO).as_posix() for p in (HERE / 'sources').rglob('*') if p.is_file() and p.name != '.gitattributes'}
        self.assertEqual(mapped, actual)

    def test_history_git_modes(self):
        records = subprocess.check_output(['git', 'ls-files', '--stage', '-z', '--', 'windows/inventory/sources/history'], cwd=REPO).split(b'\0')
        tracked = [record for record in records if record]
        self.assertTrue(tracked)
        for record in tracked:
            metadata, name = record.split(b'\t', 1)
            self.assertEqual(metadata.split()[0], b'100644', name)
            self.assertTrue(name.endswith(b'.source'), name)

    def test_history_rejects_a_runnable_filename(self):
        with tempfile.TemporaryDirectory() as tmp:
            inventory = Path(tmp) / 'windows/inventory'
            inventory.mkdir(parents=True)
            checker = inventory / 'check.py'
            checker.write_bytes((HERE / 'check.py').read_bytes())
            (inventory / 'files.tsv').write_text(
                'role\twindows_path\trepo_path\tbytes\tsha256\n'
                + 'lab\tC:\\fixture.ps1\twindows/inventory/sources/history/fixture.ps1\t1\t'
                + hashlib.sha256(b'X').hexdigest() + '\n', encoding='utf-8')
            result = subprocess.run([sys.executable, '-I', '-B', str(checker), '--repo-only'], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('historical reference must end in .source', result.stderr)

    def test_repo_only_exits_nonzero_on_drift(self):
        with tempfile.TemporaryDirectory() as tmp:
            inventory = Path(tmp) / 'windows/inventory'
            inventory.mkdir(parents=True)
            checker = inventory / 'check.py'
            checker.write_bytes((HERE / 'check.py').read_bytes())
            (inventory.parent / 'wslconfig').write_bytes(b'X')
            (inventory / 'files.tsv').write_text(
                'role\twindows_path\trepo_path\tbytes\tsha256\n'
                + 'fixture\tC:\\fixture\twindows/wslconfig\t1\t' + hashlib.sha256(b'Y').hexdigest() + '\n', encoding='utf-8')
            result = subprocess.run([sys.executable, '-I', '-B', str(checker), '--repo-only'], capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn('windows/wslconfig: changed SHA-256', result.stdout)

    def test_same_size_drift_missing_and_size_change(self):
        original = b'example\r\n'
        digest = hashlib.sha256(original).hexdigest()
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp).resolve() / 'fixture.ps1'
            self.assertTrue(compare(path, len(original), digest))
            path.write_bytes(original)
            self.assertEqual(compare(path, len(original), digest), '')
            path.write_bytes(original.upper())
            self.assertIn('changed SHA-256', compare(path, len(original), digest))
            path.write_bytes(original.rstrip())
            self.assertIn('changed size', compare(path, len(original), digest))


if __name__ == '__main__':
    unittest.main()
