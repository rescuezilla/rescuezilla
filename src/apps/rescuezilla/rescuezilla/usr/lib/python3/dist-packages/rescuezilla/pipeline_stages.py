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
"""Exit-status bookkeeping for multi-process pipelines such as

    partclone --output - | pigz | split           (backup)
    cat image.aa image.ab | pigz -d | partclone   (restore, verify)

Previously only one process of each pipeline was checked (partclone in backup, the last process in restore and
verify). A compressor or split that failed late (for example "No space left on device" while flushing the final
chunk) left a truncated image that was reported as a success, and a decompressor that failed at the end of the stream
went unnoticed.
"""

import signal
import tempfile
from dataclasses import dataclass


def new_stderr_file():
    """A temporary file to give a pipeline stage as its stderr.

    A file rather than subprocess.PIPE: nobody reads the pipe while the pipeline runs, so a chatty stage could fill the
    pipe buffer and deadlock."""
    return tempfile.TemporaryFile(mode="w+", encoding="utf-8", errors="replace")


@dataclass
class StageResult:
    label: str
    returncode: int
    stderr: str

    @property
    def killed_by_sigpipe(self):
        # Popen children get the default SIGPIPE disposition, so a stage whose reader went away dies with -SIGPIPE.
        return self.returncode == -signal.SIGPIPE

    def describe(self):
        if self.killed_by_sigpipe:
            status = (
                "was stopped by SIGPIPE (the next process in the pipeline exited first)"
            )
        elif self.returncode < 0:
            status = "was killed by signal " + str(-self.returncode)
        else:
            status = "exited with status " + str(self.returncode)
        text = self.label + " " + status
        if self.stderr.strip():
            text += ": " + self.stderr.strip()
        return text


def wait_for_stages(stages):
    """Wait for each (label, Popen, stderr_file_or_None) and return a StageResult for each.

    Call this after the stage that the caller monitors has finished: the remaining stages then end as soon as they
    have drained their input, so waiting cannot hang on a healthy pipeline."""
    results = []
    for label, proc, stderr_file in stages:
        returncode = proc.wait()
        stderr = ""
        if stderr_file is not None:
            try:
                stderr_file.seek(0)
                stderr = stderr_file.read()
            except (OSError, ValueError):
                stderr = ""
            finally:
                stderr_file.close()
        results.append(StageResult(label, returncode, stderr))
    return results


def failed_stages(results, final_stage_succeeded):
    """The stages that indicate a problem with the data.

    A stage killed by SIGPIPE only stopped because a later stage exited. If that later stage failed, its own failure is
    the real error, so the SIGPIPE stage isn't reported. If the final stage succeeded, an upstream SIGPIPE means the
    consumer finished without reading all of its input, which is reported."""
    failures = []
    for result in results:
        if result.returncode == 0:
            continue
        if result.killed_by_sigpipe and not final_stage_succeeded:
            continue
        failures.append(result)
    return failures


def describe_failures(failures):
    return "\n".join(result.describe() for result in failures)
