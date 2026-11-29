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
import shutil
import subprocess
import unittest

from mount_network_path import MountNetworkPath


class SshCommandTest(unittest.TestCase):
    def test_identity_file_options_are_separate(self):
        cmd = MountNetworkPath.build_ssh_command("2222", "/root/.ssh/id_ed25519")
        self.assertEqual(
            "ssh -p 2222 -o StrictHostKeyChecking=no -o IdentityFile=/root/.ssh/id_ed25519 -o BatchMode=yes",
            cmd,
        )

    @unittest.skipUnless(shutil.which("ssh"), "needs ssh")
    def test_ssh_accepts_the_options(self):
        # `ssh -G` parses the options and prints the resulting config without connecting.
        cmd = MountNetworkPath.build_ssh_command("2222", "/tmp/some_key").split(" ")
        out = subprocess.run(
            cmd + ["-G", "example.invalid"], capture_output=True, text=True
        )
        self.assertEqual(0, out.returncode, out.stderr)
        self.assertIn("identityfile /tmp/some_key", out.stdout)
        self.assertIn("batchmode yes", out.stdout)
        self.assertIn("port 2222", out.stdout)


class SmbServerNormalizeTest(unittest.TestCase):
    def test_forms_users_paste(self):
        for given, expected in [
            ("//nas/share", "//nas/share"),
            ("smb://nas/share", "//nas/share"),
            ("SMB://nas/share/", "//nas/share"),
            ("\\\\nas\\share\\sub", "//nas/share/sub"),
            ("nas/share", "//nas/share"),
            (" smb://192.168.1.5/backup ", "//192.168.1.5/backup"),
        ]:
            self.assertEqual(
                expected, MountNetworkPath.normalize_smb_server(given), given
            )


if __name__ == "__main__":
    unittest.main()
