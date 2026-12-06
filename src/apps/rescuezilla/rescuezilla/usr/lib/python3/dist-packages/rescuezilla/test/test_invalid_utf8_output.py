import builtins
import gettext
import io
import json
import os
import sys
import tempfile
import unittest

from logger import Logger
from utility import Utility

builtins.__dict__.setdefault("_", gettext.gettext)
import restore_manager  # noqa: E402

# GPT partition names are UTF-16, and Windows/OEM tools sometimes leave lone surrogates in them. lshw, efibootmgr and
# "sfdisk --json" print those as the UTF-8 encoding of a surrogate (eg, 0xED 0xA1 0xA6), which isn't valid UTF-8.
# These bytes are the PARTLABEL from the #673 report. 0xFF/0xA6 are the bytes efibootmgr printed in #402/#412.
LONE_SURROGATE_NAME = b"\xed\xa1\xa6\xe4\x9a\x91\xec\xa6\x93\xc7\x94\xc4\x88"
LSHW_LIKE_OUTPUT = (
    b"  *-volume:0\n       description: Windows FAT volume\n       logical name: /dev/sda1\n"
    b"       name: " + LONE_SURROGATE_NAME + b"\n"
)
EFIBOOTMGR_LIKE_OUTPUT = (
    b"BootCurrent: 0001\nBoot0002* \xff\xa6Windows Boot Manager\tHD(1,GPT)\n"
)


def printf_cmd(data):
    # printf's octal escapes emit the raw bytes; no shell or locale decoding in between.
    return ["printf", "".join("\\%03o" % b for b in data)]


class InvalidUtf8OutputTest(unittest.TestCase):
    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_run_does_not_raise_on_lshw_output(self):
        process, flat_command_string, fail_description = Utility.run(
            "Saving Info-lshw.txt", printf_cmd(LSHW_LIKE_OUTPUT), use_c_locale=True
        )
        self.assertEqual(0, process.returncode)
        self.assertIn("logical name: /dev/sda1", process.stdout)
        self.assertIn("�", process.stdout)
        self.assertIsInstance(fail_description, str)

    def test_run_writes_exact_bytes_to_output_file(self):
        # efi-nvram.dat is read back by Clonezilla's update-efi-nvram-boot-entry on restore, and Clonezilla itself
        # writes it with a shell redirect, so the saved file must hold efibootmgr's bytes unchanged.
        output_filepath = os.path.join(self.tmpdir.name, "efi-nvram.dat")
        process, _, _ = Utility.run(
            "Saving EFI NVRAM info",
            printf_cmd(EFIBOOTMGR_LIKE_OUTPUT),
            use_c_locale=True,
            output_filepath=output_filepath,
        )
        self.assertEqual(0, process.returncode)
        with open(output_filepath, "rb") as f:
            self.assertEqual(EFIBOOTMGR_LIKE_OUTPUT, f.read())

    def test_run_appends_to_output_file(self):
        # Info-lspci.txt and Info-OS-prober.txt are built from several commands appended to one file.
        output_filepath = os.path.join(self.tmpdir.name, "Info-lspci.txt")
        with open(output_filepath, "w") as f:
            f.write("header\n")
        Utility.run(
            "one", printf_cmd(b"a\xffb\n"), True, output_filepath=output_filepath
        )
        Utility.run("two", printf_cmd(b"c\n"), True, output_filepath=output_filepath)
        with open(output_filepath, "rb") as f:
            self.assertEqual(b"header\na\xffb\nc\n", f.read())

    def test_run_valid_utf8_unchanged(self):
        text = "Modèle: Samsung SSD 970 EVO — 1TB ✓\n"
        process, _, _ = Utility.run("valid", printf_cmd(text.encode("utf-8")), True)
        self.assertEqual(text, process.stdout)

    def test_run_invalid_stderr(self):
        process, _, fail_description = Utility.run(
            "stderr", ["sh", "-c", "printf 'bad \\355\\241\\246' >&2; exit 3"], True
        )
        self.assertEqual(3, process.returncode)
        self.assertIn("bad �", process.stderr)
        self.assertIn("bad �", fail_description)

    def test_json_with_invalid_bytes_still_parses(self):
        # "sfdisk --json" and "lsblk --json" print GPT names / device models raw inside JSON strings.
        sfdisk_json = (
            b'{"partitiontable": {"label": "gpt", "partitions": [{"node": "/dev/sda1", "name": "'
            + LONE_SURROGATE_NAME
            + b'"}]}}\n'
        )
        process, _, _ = Utility.run("sfdisk --json", printf_cmd(sfdisk_json), True)
        parsed = json.loads(process.stdout)
        self.assertEqual("/dev/sda1", parsed["partitiontable"]["partitions"][0]["node"])

    def test_interruptable_run_does_not_raise(self):
        process, _, fail_description = Utility.interruptable_run(
            "interruptable", printf_cmd(EFIBOOTMGR_LIKE_OUTPUT), True, lambda: False
        )
        self.assertEqual(0, process.returncode)
        self.assertIn("\ufffd\ufffdWindows Boot Manager", fail_description)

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

    def test_read_file_into_string_tolerates_invalid_bytes(self):
        # #454: an image's sda-pt.parted holding a non-UTF-8 byte made the whole image unreadable.
        filepath = os.path.join(self.tmpdir.name, "sda-pt.parted")
        with open(filepath, "wb") as f:
            f.write(b"Model: ATA \xbd\xbd disk (scsi)\nDisk /dev/sda: 500118192s\n")
        content = Utility.read_file_into_string(filepath)
        self.assertIn("Disk /dev/sda: 500118192s", content)
        self.assertIn("�", content)
        lines = Utility.read_linebreak_delimited_file_into_list(filepath)
        self.assertEqual(2, len(lines))
        filepath = os.path.join(self.tmpdir.name, "parts")
        with open(filepath, "wb") as f:
            f.write(b"sda1 sda2\xff\n")
        self.assertEqual(2, len(Utility.read_space_delimited_file_into_list(filepath)))

    def test_logger_tolerates_unencodable_text(self):
        # os.listdir() returns a file name that isn't valid UTF-8 with surrogate escapes (here byte 0xff).
        log_filepath = os.path.join(self.tmpdir.name, "clonezilla-img")
        original_stdout = sys.stdout
        sys.stdout = io.TextIOWrapper(io.BytesIO(), encoding="utf-8", errors="strict")
        try:
            logger = Logger(log_filepath)
            logger.write("Scanning /mnt/backup/caf\udcff\n")
            print("printed caf\udcff")
            logger.flush()
            logger.close()
        finally:
            sys.stdout = original_stdout
        with open(log_filepath, "rb") as f:
            self.assertEqual(
                b"Scanning /mnt/backup/caf\\udcff\nprinted caf\\udcff\n", f.read()
            )


if __name__ == "__main__":
    unittest.main()
