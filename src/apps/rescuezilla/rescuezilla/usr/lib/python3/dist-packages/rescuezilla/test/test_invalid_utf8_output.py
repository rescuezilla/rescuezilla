import builtins
import gettext
import os
import tempfile
import unittest

builtins.__dict__.setdefault("_", gettext.gettext)
import restore_manager  # noqa: E402


class InvalidUtf8OutputTest(unittest.TestCase):
    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_sfdisk_corrections_keep_non_utf8_name_bytes(self):
        # The restore filters an image's sda-pt.sf before sgdisk --zap-all's partition table is replaced. A non-UTF-8
        # byte there must neither raise nor be altered.
        sf_path = os.path.join(self.tmpdir.name, "sda-pt.sf")
        content = (
            b"label: gpt\nlast-lba: 4194270\nsector-size: 512\n\n"
            b'/dev/sda1 : start=2048, size=204800, name="\xbd\xed\xa1\xa6"\n'
        )
        with open(sf_path, "wb") as f:
            f.write(content)
        corrected_path = restore_manager.RestoreManager.do_sfdisk_corrections(
            None, sf_path
        )
        with open(corrected_path, "rb") as f:
            self.assertEqual(
                b'label: gpt\n\n/dev/sda1 : start=2048, size=204800, name="\xbd\xed\xa1\xa6"\n',
                f.read(),
            )


if __name__ == "__main__":
    unittest.main()
