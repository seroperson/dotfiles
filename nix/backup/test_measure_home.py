import os
from pathlib import Path
import runpy
import tempfile
import unittest

count = runpy.run_path(str(Path(__file__).with_name('measure-home.py')))['count']


class HomeSizeTest(unittest.TestCase):
    def test_counts_selected_files_and_hard_links_without_following_symlinks(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'cache').mkdir()
            (root / 'cache/blob').write_bytes(b'x' * 1000)
            (root / 'file').write_bytes(b'123')
            os.link(root / 'file', root / 'alias')
            (root / 'link').symlink_to(root / 'file')
            (root / 'keep').mkdir()
            (root / 'keep/yes.log').write_bytes(b'1234')
            (root / 'keep/no.log').write_bytes(b'12345')
            result = count(root, [f'{root}/cache', f'{root}/**/*.log', f'!{root}/keep/**/*.log', f'{root}/keep/no.log'])
            self.assertEqual(result, dict(files=3, pathname_bytes=10, distinct_inode_bytes=7,
                                          traversal_errors=0, exhausted_without_error=True))


if __name__ == '__main__':
    unittest.main()
