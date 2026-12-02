"""Tests for tools/host-entitle.sh: what it refuses before it signs anything.

Signing itself needs a provisioning profile from a paid Apple developer team
and its certificate, which no test machine has; the owner's run is recorded in
docs/HARDWARE_TSO_MEASUREMENT_2026-12-02.md.
"""

from __future__ import annotations

import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "host-entitle.sh"


def entitle(*args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run([str(SCRIPT), *args], capture_output=True, text=True, check=False)


def host_bundle(root: Path) -> Path:
    app = root / "Counter-Strike 2.app"
    (app / "Contents" / "MacOS").mkdir(parents=True)
    program = app / "Contents" / "MacOS" / "cs2"
    program.write_text("#!/bin/sh\n")
    program.chmod(0o755)
    with (app / "Contents" / "Info.plist").open("wb") as f:
        plistlib.dump({"CFBundleIdentifier": "local.cs2metal.native"}, f)
    return app


class HostEntitleTests(unittest.TestCase):
    def test_it_needs_all_three_arguments(self) -> None:
        done = entitle("only.app")
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("usage: host-entitle.sh", done.stderr)

    def test_a_directory_without_a_host_is_refused(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            done = entitle(str(Path(root) / "Empty.app"), str(Path(root) / "p"), "-")
            self.assertEqual(done.returncode, 1)
            self.assertIn("no host in", done.stderr)

    def test_a_missing_profile_is_refused(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            app = host_bundle(Path(root))
            done = entitle(str(app), str(Path(root) / "absent.provisionprofile"), "-")
            self.assertEqual(done.returncode, 1)
            self.assertIn("no provisioning profile", done.stderr)

    def test_an_unsigned_profile_is_refused_and_the_bundle_is_left_alone(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            app = host_bundle(Path(root))
            fake = Path(root) / "fake.provisionprofile"
            with fake.open("wb") as f:
                plistlib.dump(
                    {"Entitlements": {"com.apple.developer.cross-architecture-support": True}}, f
                )
            done = entitle(str(app), str(fake), "-")
            self.assertEqual(done.returncode, 1)
            self.assertIn("not a signed provisioning profile", done.stderr)
            with (app / "Contents" / "Info.plist").open("rb") as f:
                identifier = plistlib.load(f)["CFBundleIdentifier"]
            self.assertEqual(identifier, "local.cs2metal.native")
            self.assertFalse((app / "Contents" / "embedded.provisionprofile").exists())


if __name__ == "__main__":
    unittest.main()
