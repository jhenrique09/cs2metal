"""Tests for tools/fex-build.sh: how cs2metal's own patches reach a FEX tree,
and what the patches rely on. Nothing here fetches or builds FEX: the script
runs on a stand-in tree, with a stand-in for CMake.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
BUILD = REPO / "tools" / "fex-build.sh"
PATCHES = REPO / "native" / "fex"

FIRST = """A first patch.

--- a/file.txt
+++ b/file.txt
@@ -1,2 +1,2 @@
-one
+ONE
 two
"""

SECOND = """A second patch.

--- a/file.txt
+++ b/file.txt
@@ -1,2 +1,2 @@
 ONE
-two
+TWO
"""


def git(where: Path, *args: str) -> None:
    subprocess.run(["git", "-C", str(where), *args], check=True, capture_output=True)


class Checkout:
    """A repository holding the script and patches of its own, and a FEX tree
    as the script leaves one after the macOS port's patch."""

    def __init__(self, root: Path) -> None:
        self.repo = root / "repo"
        (self.repo / "tools").mkdir(parents=True)
        (self.repo / "native" / "fex").mkdir(parents=True)
        shutil.copy(BUILD, self.repo / "tools" / "fex-build.sh")
        git(self.repo, "init", "-q")
        self.dir = root / "fex-native"
        self.tree = self.dir / "FEX"
        self.tree.mkdir(parents=True)
        git(self.tree, "init", "-q")
        (self.tree / "file.txt").write_text("one\ntwo\n")
        # A CMake that does nothing, so the script ends after its patches.
        self.bin = root / "bin"
        self.bin.mkdir()
        stub = self.bin / "cmake"
        stub.write_text("#!/bin/sh\nexit 0\n")
        stub.chmod(0o755)

    def patch(self, name: str, text: str | None) -> None:
        path = self.repo / "native" / "fex" / name
        if text is None:
            path.unlink()
        else:
            path.write_text(text)

    def build(self) -> subprocess.CompletedProcess[str]:
        env = {"PATH": f"{self.bin}:/usr/bin:/bin:/usr/sbin", "HOME": str(self.dir.parent)}
        return subprocess.run(
            [str(self.repo / "tools" / "fex-build.sh"), str(self.dir)],
            capture_output=True,
            text=True,
            check=False,
            env=env,
        )

    def file(self) -> str:
        return (self.tree / "file.txt").read_text()


class PatchTests(unittest.TestCase):
    def setUp(self) -> None:
        self.root = tempfile.TemporaryDirectory()
        self.addCleanup(self.root.cleanup)
        self.checkout = Checkout(Path(os.path.realpath(self.root.name)))

    def test_a_tree_fetched_before_a_patch_existed_gets_it(self) -> None:
        self.checkout.patch("first.patch", FIRST)
        done = self.checkout.build()
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("applied first.patch", done.stdout)
        self.assertEqual(self.checkout.file(), "ONE\ntwo\n")

    def test_a_patch_is_applied_once(self) -> None:
        self.checkout.patch("first.patch", FIRST)
        self.assertEqual(self.checkout.build().returncode, 0)
        again = self.checkout.build()
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertNotIn("applied", again.stdout)
        self.assertEqual(self.checkout.file(), "ONE\ntwo\n")

    def test_a_patch_added_later_is_applied_on_top(self) -> None:
        self.checkout.patch("first.patch", FIRST)
        self.assertEqual(self.checkout.build().returncode, 0)
        self.checkout.patch("second.patch", SECOND)
        done = self.checkout.build()
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("applied second.patch", done.stdout)
        self.assertNotIn("applied first.patch", done.stdout)
        self.assertEqual(self.checkout.file(), "ONE\nTWO\n")

    def test_a_patch_that_changed_asks_for_a_new_tree(self) -> None:
        self.checkout.patch("first.patch", FIRST)
        self.assertEqual(self.checkout.build().returncode, 0)
        self.checkout.patch("first.patch", FIRST.replace("A first", "Another first"))
        done = self.checkout.build()
        self.assertEqual(done.returncode, 1)
        self.assertIn("first.patch changed or went away", done.stderr)
        self.assertEqual(self.checkout.file(), "ONE\ntwo\n")

    def test_a_patch_that_went_away_asks_for_a_new_tree(self) -> None:
        self.checkout.patch("first.patch", FIRST)
        self.assertEqual(self.checkout.build().returncode, 0)
        self.checkout.patch("first.patch", None)
        done = self.checkout.build()
        self.assertEqual(done.returncode, 1)
        self.assertIn("first.patch changed or went away", done.stderr)

    def test_a_tree_without_patches_builds(self) -> None:
        done = self.checkout.build()
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.checkout.file(), "one\ntwo\n")


class InterruptCheckTests(unittest.TestCase):
    def test_the_check_of_the_interrupt_page_is_left_off(self) -> None:
        # The macOS port has every block of translated code store to the
        # interrupt page, twice at an entry point: 2.4% of the game's processor
        # time (docs/JIT_INTERRUPT_CHECK_MEASUREMENT_2026-12-22.md).
        patch = (PATCHES / "interrupt-check-off.patch").read_text()
        self.assertIn("+++ b/FEXCore/Source/Interface/Core/Core.cpp", patch)
        self.assertIn("-#ifdef __APPLE__\n", patch)
        self.assertIn("-  Config.NeedsPendingInterruptFaultCheck = true;\n", patch)
        self.assertNotIn("+  Config.NeedsPendingInterruptFaultCheck", patch)
        # Upstream's own use of the check, for its gdbserver, stays.
        self.assertIn("     Config.NeedsPendingInterruptFaultCheck = true;\n", patch)

    def test_the_frontend_does_not_use_the_interrupt_page(self) -> None:
        # The patch is right only while nothing protects the page to stop a
        # thread: a frontend that starts to must turn the check back on.
        frontend = (PATCHES / "frontend.cpp").read_text()
        self.assertNotIn("InterruptFaultPage", frontend)


class TimeStampCounterTests(unittest.TestCase):
    def test_a_block_that_reads_the_counter_holds_no_address_of_the_host(self) -> None:
        # The port loads an offset from an address the frontend gives. The
        # address of anything in the host is another at the next start, and
        # FEXCore's disk cache keeps the block from one run to the next.
        patch = (PATCHES / "tsc-without-host-address.patch").read_text()
        self.assertIn("+++ b/FEXCore/Source/Interface/Core/JIT/ALUOps.cpp", patch)
        self.assertIn("+    if (FEXCore::TSCTimer.OffsetAddr == 0) {\n", patch)
        # A frontend that gives an address still gets the port's code.
        self.assertIn("+      LoadConstant(ARMEmitter::Size::i64Bit, TMP1, FEXCore::TSCTimer.OffsetAddr);\n", patch)

    def test_the_frontend_gives_no_address(self) -> None:
        frontend = (PATCHES / "frontend.cpp").read_text()
        self.assertIn("t.OffsetAddr = 0;", frontend)
        self.assertNotIn("OffsetAddr = (uint64_t)", frontend)


class PatchableImmediateTests(unittest.TestCase):
    def test_a_compiled_block_loads_an_immediate_as_a_cached_one_does(self) -> None:
        # The disk cache reads a patched immediate back from the guest's
        # bytes, sign-extended. A compiled block that emitted the decoder's
        # value was not the instructions the cache would load, and the
        # cache's validation reported one block in ten.
        patch = (PATCHES / "patchable-immediate-as-loaded.patch").read_text()
        self.assertIn("+++ b/FEXCore/Source/Interface/Core/JIT/ALUOps.cpp", patch)
        self.assertIn(" DEF_OP(PatchableGuestData) {\n", patch)
        self.assertIn("+    memcpy(&Raw, reinterpret_cast<const void*>(Op->SiteAddress), Op->SiteSize);\n", patch)
        # Only where the two agree in the bytes of the field.
        self.assertIn("+    if (((uint64_t)Live & LowMask) == (Value & LowMask)) {\n", patch)
        # The moves of addresses are left as they were.
        self.assertNotIn("+  InsertGuestPatchableMove(RelocationTypes::RELOC_GUEST_PATCHABLE_RIP_MOVE", patch)

    def test_the_patches_apply_in_the_order_of_their_names(self) -> None:
        # Two patches change the same file; a tree fetched afresh applies
        # them in the order of their names, a tree that had one already
        # applies the other on top.
        names = sorted(path.name for path in PATCHES.glob("*.patch"))
        self.assertEqual(
            names,
            [
                "interrupt-check-off.patch",
                "larger-code-buffers.patch",
                "patchable-immediate-as-loaded.patch",
                "tsc-without-host-address.patch",
            ],
        )


class CodeBufferTests(unittest.TestCase):
    def test_the_buffers_go_from_64_mb_to_512_mb(self) -> None:
        patch = (PATCHES / "larger-code-buffers.patch").read_text()
        self.assertIn("-static constexpr size_t MAX_CODE_SIZE = 1024 * 1024 * 128;\n", patch)
        self.assertIn("+static constexpr size_t MAX_CODE_SIZE = 1024 * 1024 * 512;\n", patch)
        self.assertIn("-static constexpr size_t INITIAL_CODE_SIZE = 1024 * 1024 * 16;\n", patch)
        self.assertIn("+static constexpr size_t INITIAL_CODE_SIZE = 1024 * 1024 * 64;\n", patch)

    def test_threads_that_fill_a_buffer_together_start_one(self) -> None:
        # Each asked for a larger one in turn, and all but the last lost what
        # they had translated into theirs.
        patch = (PATCHES / "larger-code-buffers.patch").read_text()
        self.assertIn("-    CurrentCodeBuffer = SharedCodeBuffers.StartLargerCodeBuffer();\n", patch)
        self.assertIn(
            "+    CurrentCodeBuffer = Latest != PrevCodeBuffer ? std::move(Latest) : "
            "SharedCodeBuffers.StartLargerCodeBuffer();\n",
            patch,
        )

    def test_no_other_patch_changes_the_files_it_does(self) -> None:
        # It is second by its name and last on a tree that had the others, so
        # it must apply either way.
        mine = ("CPUBackend.cpp", "SharedCodeBufferManager.cpp", "SharedCodeBufferManager.h")
        for other in PATCHES.glob("*.patch"):
            if other.name == "larger-code-buffers.patch":
                continue
            text = other.read_text()
            for name in mine:
                self.assertNotIn(f"+++ b/FEXCore/Source/Interface/Core/{name}\n", text, other.name)

    def test_the_frontend_reports_what_the_patch_counts(self) -> None:
        patch = (PATCHES / "larger-code-buffers.patch").read_text()
        frontend = (PATCHES / "frontend.cpp").read_text()
        for counter in ("cs2metal_code_bytes", "cs2metal_code_buffers"):
            self.assertIn(f"+std::atomic<uint64_t> {counter} {{}};\n", patch)
            self.assertIn(f"extern std::atomic<uint64_t> {counter};", frontend)
        self.assertIn("MB of code in %llu buffers", frontend)


class TranslationCacheTests(unittest.TestCase):
    def test_the_cache_is_on_only_where_the_host_names_a_directory(self) -> None:
        frontend = (PATCHES / "frontend.cpp").read_text()
        on = frontend.index("FEXCore::Config::Set(FEXCore::Config::CONFIG_DISKCACHE, \"1\");")
        asked = frontend.rindex("if (translations && *translations) {", 0, on)
        self.assertLess(on - asked, 1200)
        # The environment is read after it, so FEX_DISKCACHE=0 still wins.
        self.assertLess(on, frontend.index("for (const auto &[name, option] : env_options)"))

    def test_the_directory_is_named_by_what_fexcore_does_not_key(self) -> None:
        # FEXCore keys its files by its options and the processor's features.
        # The memory order and the time-stamp counter's ratio are the
        # frontend's, and a block made under one is wrong under another.
        frontend = (PATCHES / "frontend.cpp").read_text()
        self.assertIn('"%s-order-%u-%u/", g_hw_tso ? "processor" : "software"', frontend)
        decided = frontend.index("if (set && set(1) == KERN_SUCCESS) g_hw_tso = set;")
        self.assertLess(decided, frontend.index('"%s-order-%u-%u/"'))


class CounterTests(unittest.TestCase):
    def test_the_counters_are_written_where_the_variable_says(self) -> None:
        # A measurement of what FEXCore compiles cites this variable; the
        # document that lists the diagnostics must know it.
        frontend = (PATCHES / "frontend.cpp").read_text()
        self.assertIn('getenv("CS2METAL_FEX_STATS")', frontend)
        self.assertIn("t->fex->ThreadStats = stats;", frontend)
        # The time FEXCore counts is of every entry to its compiler, and most
        # entries in a match find a block compiled already: the line gives
        # their count beside it, for a thread that ended as for one running.
        self.assertEqual(frontend.count("AccumulatedCacheMissCount"), 2)
        self.assertIn("blocks not in a thread's own table", frontend)
        doc = (REPO / "docs" / "NATIVE_HOST.md").read_text()
        self.assertIn("| `CS2METAL_FEX_STATS=<file>` |", doc)


if __name__ == "__main__":
    unittest.main()
