# ----------------------------------------------------------------------
#   Copyright (C) 2012 RedoBackup.org
#   Copyright (C) 2003-2025 Steven Shiau <steven _at_ clonezilla org>
#   Copyright (C) 2019-2025 Rescuezilla.com <rescuezilla@gmail.com>
# ----------------------------------------------------------------------
#   This program is free software: you can redistribute it and/or modify
#   it under the terms of the GNU General Public License as published by
#   the Free Software Foundation, either version 3 of the License, or
#   (at your option) any later version.
#
#   This program is distributed in the hope that it will be useful,
#   but WITHOUT ANY WARRANTY; without even the implied warranty of
#   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#   GNU General Public License for more details.
#
#   You should have received a copy of the GNU General Public License
#   along with this program.  If not, see <http://www.gnu.org/licenses/>.
# ----------------------------------------------------------------------
import gzip
import os
import shutil
import tempfile
import unittest

from parser.clonezilla_image import ClonezillaImage


class UnsplitClonezillaImageTest(unittest.TestCase):
    """Clonezilla saves images without a ".aa" suffix when splitting is off (its current default). Those
    partitions were reported missing and skipped on restore."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def _write(self, name):
        with gzip.open(os.path.join(self.tmp, name), "wb") as f:
            f.write(b"\0" * 4096)

    def test_unsplit_partclone_image(self):
        self._write("nvme0n1p1.vfat-ptcl-img.zst")
        d = ClonezillaImage.scan_backup_image(self.tmp, "nvme0n1p1", False)
        self.assertEqual("partclone", d["type"])
        self.assertEqual("vfat", d["filesystem"])
        self.assertEqual(1, len(d["absolute_filename_glob_list"]))

    def test_unsplit_dd_and_ntfsclone_images(self):
        self._write("sda2.dd-img")
        self._write("sda3.ntfs-img")
        self.assertEqual(
            "dd", ClonezillaImage.scan_backup_image(self.tmp, "sda2", False)["type"]
        )
        self.assertEqual(
            "ntfsclone",
            ClonezillaImage.scan_backup_image(self.tmp, "sda3", False)["type"],
        )

    def test_split_images_still_preferred_and_complete(self):
        self._write("sda1.ext4-ptcl-img.gz.aa")
        self._write("sda1.ext4-ptcl-img.gz.ab")
        d = ClonezillaImage.scan_backup_image(self.tmp, "sda1", False)
        self.assertEqual(2, len(d["absolute_filename_glob_list"]))

    def test_prefix_does_not_match_a_longer_device_name(self):
        self._write("sda11.ext4-ptcl-img.gz")
        self.assertNotIn(
            "type", ClonezillaImage.scan_backup_image(self.tmp, "sda1", False)
        )


if __name__ == "__main__":
    unittest.main()
