"""Tests for tools/host-bundle.sh, with a stand-in for the host program."""

from __future__ import annotations

import os
import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "host-bundle.sh"


class HostBundleTests(unittest.TestCase):
    def bundle(
        self, root: Path, *extra: str, fossilize: Path | None = None
    ) -> tuple[Path, subprocess.CompletedProcess[str]]:
        program = root / "built"
        program.write_text("#!/bin/sh\necho host \"$@\"\n")
        app = root / "bin" / "Counter-Strike 2.app"
        # A home of its own, where no Fossilize was built, unless one is given.
        env = {k: v for k, v in os.environ.items() if k != "CS2METAL_FOSSILIZE_DIR"}
        env["HOME"] = str(root)
        if fossilize is not None:
            env["CS2METAL_FOSSILIZE_DIR"] = str(fossilize)
        done = subprocess.run(
            [str(SCRIPT), str(app), str(program), *extra],
            capture_output=True,
            text=True,
            check=False,
            env=env,
        )
        return app, done

    @staticmethod
    def fake_fossilize(root: Path) -> Path:
        lib = root / "fossilize"
        lib.mkdir()
        for tool in ("fossilize-replay", "fossilize-merge-db"):
            (lib / tool).write_text(f"#!/bin/sh\necho {tool}\n")
        (lib / "libVkLayer_fossilize.dylib").write_bytes(b"layer")
        (lib / "VkLayer_fossilize.json").write_text(
            '{"layer": {"name": "VK_LAYER_fossilize", "library_path": "./libVkLayer_fossilize.dylib"}}'
        )
        (lib / "LICENSE").write_text("MIT")
        return lib

    def test_fossilize_goes_beside_the_host_with_its_layer(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            app, done = self.bundle(Path(root), fossilize=self.fake_fossilize(Path(root)))
            self.assertEqual(done.returncode, 0, done.stderr)
            macos = app / "Contents" / "MacOS"
            self.assertEqual(
                sorted(p.name for p in macos.iterdir()),
                ["cs2", "fossilize-merge-db", "fossilize-replay"],
            )
            out = subprocess.run([str(macos / "fossilize-replay")], capture_output=True, text=True, check=True)
            self.assertEqual(out.stdout, "fossilize-replay\n")
            layer = app / "Contents" / "Frameworks" / "libVkLayer_fossilize.dylib"
            self.assertEqual(layer.read_bytes(), b"layer")
            manifest = app / "Contents" / "Resources" / "vulkan" / "explicit_layer.d" / "VkLayer_fossilize.json"
            self.assertIn('"library_path": "../../../Frameworks/libVkLayer_fossilize.dylib"', manifest.read_text())
            self.assertEqual((manifest.parent / "../../../Frameworks/libVkLayer_fossilize.dylib").resolve(), layer.resolve())

    def test_a_named_fossilize_that_is_missing_is_an_error(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            _, done = self.bundle(Path(root), fossilize=Path(root) / "absent")
            self.assertEqual(done.returncode, 1)
            self.assertIn("no Fossilize", done.stderr)

    def test_the_bundle_declares_a_game_that_supports_game_mode(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            app, done = self.bundle(Path(root), "abc1234")
            self.assertEqual(done.returncode, 0, done.stderr)
            with (app / "Contents" / "Info.plist").open("rb") as file:
                info = plistlib.load(file)
            self.assertEqual(info["CFBundleExecutable"], "cs2")
            self.assertEqual(info["CFBundlePackageType"], "APPL")
            self.assertEqual(info["CFBundleIdentifier"], "local.cs2metal.host")
            self.assertEqual(info["CFBundleShortVersionString"], "abc1234")
            self.assertTrue(info["LSApplicationCategoryType"].endswith("-games"))
            self.assertIs(info["LSSupportsGameMode"], True)
            self.assertIs(info["GCSupportsGameMode"], True)
            self.assertIn("voice chat", info["NSMicrophoneUsageDescription"])

    def test_an_identifier_can_be_given_for_a_second_host(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            app, done = self.bundle(Path(root), "abc1234", "local.cs2metal.native")
            self.assertEqual(done.returncode, 0, done.stderr)
            with (app / "Contents" / "Info.plist").open("rb") as file:
                info = plistlib.load(file)
            self.assertEqual(info["CFBundleIdentifier"], "local.cs2metal.native")
            self.assertEqual(info["CFBundleShortVersionString"], "abc1234")

    def test_the_program_runs_from_inside_the_bundle(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            app, _ = self.bundle(Path(root))
            program = app / "Contents" / "MacOS" / "cs2"
            self.assertTrue(os.access(program, os.X_OK))
            out = subprocess.run([str(program), "run"], capture_output=True, text=True, check=True)
            self.assertEqual(out.stdout, "host run\n")
            self.assertEqual(sorted(p.name for p in program.parent.iterdir()), ["cs2"])

    def test_a_second_run_replaces_the_program_and_keeps_an_icon(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            app, _ = self.bundle(Path(root))
            icon = app / "Contents" / "Resources" / "icon.icns"
            icon.write_bytes(b"icon")
            (Path(root) / "built").write_text("#!/bin/sh\necho newer\n")
            done = subprocess.run(
                [str(SCRIPT), str(app), str(Path(root) / "built")],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(done.returncode, 0, done.stderr)
            program = app / "Contents" / "MacOS" / "cs2"
            out = subprocess.run([str(program)], capture_output=True, text=True, check=True)
            self.assertEqual(out.stdout, "newer\n")
            self.assertEqual(icon.read_bytes(), b"icon")

    def test_the_program_of_an_older_bundle_is_removed(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            app, _ = self.bundle(Path(root))
            old = app / "Contents" / "MacOS" / "cs2metal"
            old.write_text("#!/bin/sh\necho old\n")
            _, done = self.bundle(Path(root))
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertEqual(sorted(p.name for p in old.parent.iterdir()), ["cs2"])

    def test_a_missing_program_is_an_error_and_makes_nothing(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            app = Path(root) / "Counter-Strike 2.app"
            done = subprocess.run(
                [str(SCRIPT), str(app), str(Path(root) / "absent")],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(done.returncode, 1)
            self.assertFalse(app.exists())


if __name__ == "__main__":
    unittest.main()
