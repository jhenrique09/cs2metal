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


class TranslationsTests(unittest.TestCase):
    """run.sh asks the host to keep its translations (docs/TRANSLATION_CACHE_DECISION.md)."""

    def directory(self, environment: dict[str, str]) -> str:
        # The line of run.sh itself, with common.sh's directory.
        line = [
            text
            for text in (ROOT / "run.sh").read_text().splitlines()
            if text.startswith("export CS2METAL_TRANSLATIONS=")
        ]
        self.assertEqual(len(line), 1)
        done = subprocess.run(
            ["bash", "-euo", "pipefail", "-c", f'. "{COMMON}"; {line[0]}; printf %s "$CS2METAL_TRANSLATIONS"'],
            capture_output=True,
            text=True,
            check=True,
            env={"PATH": "/usr/bin:/bin", "HOME": "/somewhere", **environment},
        )
        return done.stdout

    def test_they_are_kept_beside_the_other_data(self) -> None:
        self.assertEqual(self.directory({}), "/somewhere/cs2-metal/data/translations")

    def test_the_environment_says_where_or_not_at_all(self) -> None:
        self.assertEqual(self.directory({"CS2METAL_TRANSLATIONS": "/elsewhere"}), "/elsewhere")
        # Set to nothing, the host keeps none.
        self.assertEqual(self.directory({"CS2METAL_TRANSLATIONS": ""}), "")


if __name__ == "__main__":
    unittest.main()
