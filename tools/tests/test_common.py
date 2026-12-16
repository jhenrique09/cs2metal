"""Tests of the shell helpers of tools/common.sh that no other test covers."""

from __future__ import annotations

import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
COMMON = ROOT / "tools" / "common.sh"


class QuietlyTests(unittest.TestCase):
    def run_script(self, script: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["bash", "-euo", "pipefail", "-c", f'. "{COMMON}"; {script}'], capture_output=True, text=True, check=False
        )

    def test_a_command_that_succeeds_says_nothing(self) -> None:
        done = self.run_script("quietly sh -c 'echo out; echo err >&2'; echo after")
        self.assertEqual((done.returncode, done.stdout, done.stderr), (0, "after\n", ""))

    def test_a_command_that_fails_says_what_and_why_and_stops_the_script(self) -> None:
        done = self.run_script("quietly sh -c 'echo Resource busy >&2; exit 16'; echo after")
        self.assertEqual((done.returncode, done.stdout), (16, ""))
        self.assertIn("failed with status 16: sh -c", done.stderr)
        self.assertIn("Resource busy\n", done.stderr)

    def test_the_disk_image_is_made_without_hiding_errors(self) -> None:
        # hdiutil's -quiet hides its errors too: the packaging of 0.1.18 failed
        # once without a word of why.
        script = (ROOT / "tools" / "package-app.sh").read_text()
        calls = [line for line in script.splitlines() if "hdiutil " in line and not line.startswith("#")]
        self.assertEqual(len(calls), 4)
        for line in calls:
            self.assertNotIn("-quiet", line)
            self.assertEqual(line.count("hdiutil "), line.count("quietly hdiutil "), line)


if __name__ == "__main__":
    unittest.main()
