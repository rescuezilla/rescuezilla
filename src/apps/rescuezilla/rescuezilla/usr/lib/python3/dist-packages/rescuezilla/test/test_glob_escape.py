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
import gzip
import os
import shutil
import tempfile
import unittest
from unittest import mock

from parser.clonezilla_image import ClonezillaImage
from parser.foxclone_image import FoxcloneImage
from parser.redobackup_legacy_image import RedoBackupLegacyImage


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


class GlobCharactersInImageFilenameTest(unittest.TestCase):
    """Image file names can also contain glob characters, because the user names the image. The prefix taken from
    the file name must be escaped as well as the folder."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def _write(self, name, content=""):
        path = os.path.join(self.tmp, name)
        with open(path, "w") as f:
            f.write(content)
        return path

    def test_foxclone_finds_partition_image_when_name_has_brackets(self):
        backup_path = self._write(
            "my [old].backup",
            "07 Mar 2021, 09:49\nCompression:YES\nSplit files:NO\nModel:ATA VBOX HARDDISK\nSerial:1\n"
            "Mount point:sdi\nPartition:sdi1 : ext4 : primary : 1MB : 50% used\nBlocks:sdi1,256\nEnd\n",
        )
        self._write(
            "my [old].sfdisk",
            "label: dos\ndevice: /dev/sdi\nunit: sectors\n\n/dev/sdi1 : start=2048, size=2048, type=83\n",
        )
        self._write("my [old].grub")
        image_path = os.path.join(self.tmp, "my [old].sdi1.img.gz")
        with gzip.open(image_path, "wb") as f:
            f.write(b"partclone")
        image = FoxcloneImage(backup_path, "my [old].backup", "my [old].backup")
        self.assertEqual(
            [image_path],
            image.image_format_dict_dict["sdi1"]["absolute_filename_glob_list"],
        )

    def test_redo_0_9_2_finds_partition_image_in_a_folder_with_brackets(self):
        folder = os.path.join(self.tmp, "backup [2024]")
        os.makedirs(folder)
        redo_path = os.path.join(folder, "20200101.redo")
        for name, content in [
            ("20200101.redo", "sda1\n"),
            ("20200101.size", "1048576"),
            ("20200101.mbr", "x" * 32256),
        ]:
            with open(os.path.join(folder, name), "w") as f:
                f.write(content)
        image_path = os.path.join(folder, "20200101_part1")
        open(image_path, "w").close()
        with (
            mock.patch(
                "parser.redobackup_legacy_image.Partclone.get_partclone_info_dict",
                return_value={"filesystem": "ext4"},
            ),
            mock.patch.object(
                RedoBackupLegacyImage,
                "_compute_partition_size_byte_estimate",
                return_value=0,
            ),
        ):
            image = RedoBackupLegacyImage(redo_path, "20200101.redo", "20200101.redo")
        self.assertEqual(
            [image_path],
            image.image_format_dict_dict["sda1"]["absolute_filename_glob_list"],
        )


if __name__ == "__main__":
    unittest.main()
