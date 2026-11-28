"""Tests for tools/guest-profile.py, with a made-up profile and boot log."""

from __future__ import annotations

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "guest-profile.py"

LOG = """\
cs2metal: map 0x10000000-0x10004000 offset 0x0 /game/bin/libone.so
cs2metal: map 0x10001000-0x10002000 offset 0x1000 /game/bin/libone.so (copied)
noise that is not a mapping
cs2metal: map 0x20000000-0x20008000 offset 0x0 /runtime/libtwo.so.6
cs2metal: map 0x10000000-0x10004000 offset 0x0 /game/bin/libthree.so
"""

PROFILE = """\
G main 20000010 50
G main 10001234 20
G Pool/0 30000000 10
H main libsystem_kernel.dylib`__ulock_wait2 15
H Pool/0 Some Helper`work 5
"""


class GuestProfileTests(unittest.TestCase):
    def report(self, *extra: str, profile: str = PROFILE) -> subprocess.CompletedProcess[str]:
        with tempfile.TemporaryDirectory() as root:
            log = Path(root) / "boot.err"
            log.write_text(LOG)
            samples = Path(root) / "boot.profile"
            samples.write_text(profile)
            return subprocess.run(
                [sys.executable, str(SCRIPT), str(samples), str(log), *extra],
                capture_output=True,
                text=True,
                check=False,
            )

    def test_samples_are_summed_by_module_and_host_function(self) -> None:
        done = self.report()
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("100 samples: 80.0% in guest code, 20.0% in the host", done.stdout)
        self.assertIn(" 50.0%  libtwo.so.6", done.stdout)
        self.assertIn(" 15.0%  libsystem_kernel.dylib`__ulock_wait2", done.stdout)
        self.assertIn("  5.0%  Some Helper`work", done.stdout)
        self.assertIn(" 85.0%  main", done.stdout)

    def test_an_address_belongs_to_the_latest_mapping_that_holds_it(self) -> None:
        done = self.report()
        self.assertIn(" 20.0%  libthree.so", done.stdout)
        self.assertNotIn("libone.so", done.stdout)

    def test_an_address_in_no_file_is_generated_code(self) -> None:
        done = self.report()
        self.assertIn(" 10.0%  (not a file: generated code)", done.stdout)

    def test_one_thread_can_be_kept(self) -> None:
        done = self.report("--thread", "Pool")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("15 samples: 66.7% in guest code, 33.3% in the host", done.stdout)
        self.assertNotIn("libtwo", done.stdout)

    def test_an_empty_profile_is_an_error_not_a_traceback(self) -> None:
        done = self.report(profile="")
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("no samples", done.stderr)
        self.assertNotIn("Traceback", done.stderr)

    def test_a_malformed_line_is_skipped(self) -> None:
        done = self.report(profile=PROFILE + "garbage\nG main zz 3\n")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("100 samples", done.stdout)


if __name__ == "__main__":
    unittest.main()
