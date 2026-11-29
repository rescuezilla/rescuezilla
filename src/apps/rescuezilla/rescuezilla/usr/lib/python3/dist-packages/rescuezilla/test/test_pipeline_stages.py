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
import os
import resource
import shutil
import subprocess
import tempfile
import unittest

import pipeline_stages


def _limit_file_size(max_bytes):
    def fn():
        resource.setrlimit(resource.RLIMIT_FSIZE, (max_bytes, max_bytes))

    return fn


class PipelineStagesTest(unittest.TestCase):
    """Real processes, wired the way backup_manager wires partclone | compressor | split."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def _backup_like_pipeline(
        self, split_preexec=None, producer_cmd=("head", "-c", "2097152", "/dev/urandom")
    ):
        # Stand-in for partclone: writes some data and exits 0.
        producer = subprocess.Popen(list(producer_cmd), stdout=subprocess.PIPE)
        comp_err = pipeline_stages.new_stderr_file()
        compressor = subprocess.Popen(
            ["gzip", "-1", "--stdout"],
            stdin=producer.stdout,
            stdout=subprocess.PIPE,
            stderr=comp_err,
        )
        split_err = pipeline_stages.new_stderr_file()
        split = subprocess.Popen(
            [
                "split",
                "--suffix-length=2",
                "--bytes=4GB",
                "-",
                os.path.join(self.tmp, "img."),
            ],
            stdin=compressor.stdout,
            stdout=subprocess.PIPE,
            stderr=split_err,
            preexec_fn=split_preexec,
        )
        producer.stdout.close()
        compressor.stdout.close()
        self.assertEqual(producer.wait(), 0)
        results = pipeline_stages.wait_for_stages(
            [("gzip", compressor, comp_err), ("split", split, split_err)]
        )
        return pipeline_stages.failed_stages(
            results, final_stage_succeeded=results[-1].returncode == 0
        )

    def test_healthy_pipeline_has_no_failures(self):
        self.assertEqual(self._backup_like_pipeline(), [])

    def test_split_failing_late_is_reported_although_the_producer_succeeded(self):
        # Like a destination that runs out of space: split can't write past 64 KiB. Before this change only the
        # producer (partclone) was checked, so this truncated image counted as a successful backup.
        # The producer's 32 KiB fits in the pipe buffer, so it exits 0 before split even starts writing, exactly like
        # partclone finishing while the final compressed chunk is still being flushed.
        failures = self._backup_like_pipeline(
            split_preexec=_limit_file_size(0),
            producer_cmd=("head", "-c", "32768", "/dev/urandom"),
        )
        self.assertIn("split", [f.label for f in failures])
        self.assertIn(
            "split was killed by signal", pipeline_stages.describe_failures(failures)
        )

    def test_decompressor_error_is_reported_when_consumer_succeeds(self):
        # Restore/verify shape: cat | gzip -d | consumer. A truncated gzip stream makes gzip fail at the end; the
        # consumer (here `cat > file`) still exits 0.
        good = os.path.join(self.tmp, "good.gz")
        with open(good, "wb") as f:
            subprocess.run(
                ["gzip", "--stdout"], input=os.urandom(200000), stdout=f, check=True
            )
        truncated = os.path.join(self.tmp, "truncated.gz")
        with open(good, "rb") as src, open(truncated, "wb") as dst:
            dst.write(src.read()[:-100])
        cat_err = pipeline_stages.new_stderr_file()
        cat = subprocess.Popen(
            ["cat", truncated], stdout=subprocess.PIPE, stderr=cat_err
        )
        dec_err = pipeline_stages.new_stderr_file()
        dec = subprocess.Popen(
            ["gzip", "-d", "--stdout"],
            stdin=cat.stdout,
            stdout=subprocess.PIPE,
            stderr=dec_err,
        )
        consumer = subprocess.Popen(["sh", "-c", "cat > /dev/null"], stdin=dec.stdout)
        cat.stdout.close()
        dec.stdout.close()
        self.assertEqual(consumer.wait(), 0)
        results = pipeline_stages.wait_for_stages(
            [("cat", cat, cat_err), ("gzip", dec, dec_err)]
        )
        failures = pipeline_stages.failed_stages(results, final_stage_succeeded=True)
        self.assertEqual(["gzip"], [f.label for f in failures])
        self.assertIn("gzip exited with status 1", failures[0].describe())
        self.assertIn("unexpected end of file", failures[0].describe())

    def test_sigpipe_upstream_is_not_blamed_when_the_consumer_failed(self):
        cat = subprocess.Popen(
            ["cat", "/dev/zero"],
            stdout=subprocess.PIPE,
            stderr=pipeline_stages.new_stderr_file(),
        )
        consumer = subprocess.Popen(
            ["sh", "-c", "head -c 10 > /dev/null; exit 3"], stdin=cat.stdout
        )
        cat.stdout.close()
        self.assertEqual(consumer.wait(), 3)
        results = pipeline_stages.wait_for_stages([("cat", cat, None)])
        self.assertTrue(results[0].killed_by_sigpipe)
        self.assertEqual(
            pipeline_stages.failed_stages(results, final_stage_succeeded=False), []
        )
        # ...but a consumer that "succeeded" without reading all its input is suspicious and is reported.
        self.assertEqual(
            len(pipeline_stages.failed_stages(results, final_stage_succeeded=True)), 1
        )


if __name__ == "__main__":
    unittest.main()
