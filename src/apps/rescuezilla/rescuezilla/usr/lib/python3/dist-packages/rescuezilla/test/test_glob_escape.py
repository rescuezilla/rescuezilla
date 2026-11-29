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
import glob
import os
import shutil
import tempfile
import unittest

from parser.clonezilla_image import ClonezillaImage


class BracketsInImagePathTest(unittest.TestCase):
    """Image folders containing glob characters such as "[2024]" were not found, and the backup clean-up glob
    could match another backup's files."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def _make_image_dir(self, name):
        d = os.path.join(self.tmp, name)
        os.makedirs(d)
        for f in ["sda1.ext4-ptcl-img.gz.aa", "sda1.ext4-ptcl-img.gz.ab"]:
            open(os.path.join(d, f), "w").close()
        return d

    def test_scan_finds_partition_images_in_a_folder_with_brackets(self):
        d = self._make_image_dir("backup [2024]")
        image_format_dict = ClonezillaImage.scan_backup_image(d, "sda1", False)
        self.assertEqual("partclone", image_format_dict["type"])
        self.assertEqual(2, len(image_format_dict["absolute_filename_glob_list"]))

    def test_unescaped_pattern_matches_a_different_folder(self):
        # Why the backup clean-up must escape: "[ab]" is a character class, so the unescaped pattern for a backup in
        # folder "[ab]" matches files in folder "a".
        other = self._make_image_dir("a")
        target_prefix = os.path.join(self.tmp, "[ab]", "sda1.ext4-ptcl-img.gz.")
        self.assertEqual(2, len(glob.glob(target_prefix + "*")))
        self.assertEqual([], glob.glob(glob.escape(target_prefix) + "*"))
        self.assertTrue(os.path.isdir(other))


if __name__ == "__main__":
    unittest.main()
