import builtins
import gettext
import threading
import types
import unittest

from utility import Utility

builtins.__dict__.setdefault("_", gettext.gettext)
import backup_manager  # noqa: E402


class BackupHardwareInfoTest(unittest.TestCase):
    # lshw, dmidecode, lspci and efibootmgr only save reference info, so a failure is noted in the summary, not fatal.
    def test_informational_failure_noted_once_with_short_detail(self):
        fake = types.SimpleNamespace(
            summary_message="",
            summary_message_lock=threading.Lock(),
            informational_failure_noted=False,
        )
        # Two failures, eg "lspci" and "lspci -n" on a board with no PCI bus.
        for _ in range(2):
            process, flat, _ = Utility.run(
                "x",
                [
                    "sh",
                    "-c",
                    "seq 500; echo 'lspci: Cannot open /sys/bus/pci/devices' >&2; exit 1",
                ],
                True,
            )
            backup_manager.BackupManager._note_informational_failure(
                fake, process, flat
            )
        self.assertEqual(
            1, fake.summary_message.count("Could not save some hardware information")
        )
        self.assertEqual(2, fake.summary_message.count("(exit code 1)"))
        self.assertIn("Cannot open /sys/bus/pci/devices", fake.summary_message)
        self.assertNotIn("\n250\n", fake.summary_message)


if __name__ == "__main__":
    unittest.main()
