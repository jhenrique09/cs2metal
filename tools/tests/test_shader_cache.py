"""Tests for the shader cache step of tools/common.sh (use_shader_cache), with a
stand-in for the host program. Nothing here starts the game or Fossilize."""

from __future__ import annotations

import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

COMMON = Path(__file__).resolve().parents[1] / "common.sh"
BUILD = Path(__file__).resolve().parents[1] / "fossilize-build.sh"


def pinned_stamp() -> str:
    text = BUILD.read_text()
    commit = re.search(r"^FOSSILIZE_REV=([0-9a-f]{40})$", text, re.MULTILINE)
    level = re.search(r"^PATCH_LEVEL=([0-9]+)$", text, re.MULTILINE)
    assert commit and level, "tools/fossilize-build.sh pins a full commit and a patch level"
    return f"{commit.group(1)}+{level.group(1)}"


def built(root: Path, stamp: str) -> Path:
    """A stand-in for what the build leaves in <dir>/lib."""
    lib = root / "fossilize" / "lib"
    lib.mkdir(parents=True)
    for name in ("libVkLayer_fossilize.dylib", "fossilize-replay"):
        (lib / name).write_text("built\n")
    (lib / "FOSSILIZE_REV").write_text(stamp + "\n")
    return lib.parent


class BuildTests(unittest.TestCase):
    def test_the_pinned_build_is_not_built_again(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            directory = built(Path(root), pinned_stamp())
            done = subprocess.run([str(BUILD), str(directory)], capture_output=True, text=True, check=False)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertIn("already built", done.stdout)

    def test_a_build_with_other_patches_is_built_again(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            directory = built(Path(root), pinned_stamp() + "0")
            # Without CMake and Ninja the build stops before it fetches anything.
            done = subprocess.run(
                [str(BUILD), str(directory)],
                capture_output=True,
                text=True,
                check=False,
                env={"PATH": "/usr/bin:/bin", "HOME": root},
            )
            self.assertEqual(done.returncode, 1)
            self.assertIn("not found", done.stderr)



def host_bundle(root: Path, prepare: str, fossilize: bool = True) -> Path:
    """A host bundle whose program answers `shaders prepare` with the shell
    lines in `prepare`, and records its arguments and environment."""
    macos = root / "Counter-Strike 2.app" / "Contents" / "MacOS"
    macos.mkdir(parents=True)
    host = macos / "cs2"
    host.write_text(
        "#!/bin/sh\n"
        f'echo "$*" > "{root}/args"\n'
        f'echo "$CS2METAL_PIPELINE_LAYER|$CS2METAL_PIPELINE_CACHE" > "{root}/env"\n'
        f"{prepare}\n"
    )
    host.chmod(0o755)
    if fossilize:
        replayer = macos / "fossilize-replay"
        replayer.write_text("#!/bin/sh\n")
        replayer.chmod(0o755)
        layer = macos.parent / "Resources" / "vulkan" / "explicit_layer.d"
        layer.mkdir(parents=True)
        (layer / "VkLayer_fossilize.json").write_text("{}")
    return host


class ShaderCacheTests(unittest.TestCase):
    def use(self, root: Path, host: Path, **extra: str) -> subprocess.CompletedProcess[str]:
        env = {
            "PATH": os.environ["PATH"],
            "HOME": str(root),
            "CS2METAL_HOME": str(root / "home"),
            "CS2METAL_VULKAN_LOADER": "/loader/libvulkan.1.dylib",
            **extra,
        }
        script = f'. "{COMMON}"; use_shader_cache "{host}"; echo "after ${{CS2METAL_PIPELINE_CACHE:-}}"'
        return subprocess.run(["bash", "-euc", script], capture_output=True, text=True, check=False, env=env)

    def test_the_record_is_turned_on_and_the_cache_prepared(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            host = host_bundle(root, 'echo "progress 0 3"; echo "progress 3 3"; echo replayed >&2')
            done = self.use(root, host)
            self.assertEqual(done.returncode, 0, done.stderr)
            record = root / "home" / "data" / "pipelines"
            self.assertEqual(
                (root / "args").read_text().strip(),
                f"shaders prepare --record {record} --loader /loader/libvulkan.1.dylib",
            )
            layer = host.parent.parent / "Resources" / "vulkan" / "explicit_layer.d"
            self.assertEqual((root / "env").read_text().strip(), f"{layer}|{record}")
            self.assertIn("preparing shaders, 3 of 3", done.stdout)
            self.assertIn(f"after {record}", done.stdout)
            self.assertIn("replayed", (root / "home" / "logs" / "shaders.log").read_text())

    def test_a_failed_preparation_is_said_and_the_start_goes_on(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            host = host_bundle(root, "echo broken >&2; exit 3")
            done = self.use(root, host)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertIn("shaders were not prepared (status 3", done.stdout)
            self.assertIn("after ", done.stdout)

    def test_a_bundle_without_fossilize_records_nothing(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            host = host_bundle(root, "exit 0", fossilize=False)
            done = self.use(root, host)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertFalse((root / "args").exists())
            self.assertEqual(done.stdout.strip(), "after")

    def test_the_owner_can_leave_it_out(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            host = host_bundle(root, "exit 0")
            done = self.use(root, host, CS2METAL_NO_PIPELINE_RECORD="1")
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertFalse((root / "args").exists())


if __name__ == "__main__":
    unittest.main()
