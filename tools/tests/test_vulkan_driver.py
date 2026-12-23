"""Tests for the pinned Vulkan driver: tools/moltenvk-build.sh and the helpers
of tools/common.sh that install it and name it to the Vulkan loader. Nothing
here fetches or builds MoltenVK."""

from __future__ import annotations

import json
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
BUILD = TOOLS / "moltenvk-build.sh"
COMMON = TOOLS / "common.sh"


PATCHES = TOOLS / "moltenvk"


def pinned_commit() -> str:
    found = re.search(r"^MOLTENVK_REV=([0-9a-f]{40})$", BUILD.read_text(), re.MULTILINE)
    assert found, "tools/moltenvk-build.sh pins a full commit"
    return found.group(1)


def pinned_stamp() -> str:
    """What a build of the pinned commit with this checkout's patches records."""
    found = re.search(r"^PATCH_LEVEL=([0-9]+)$", BUILD.read_text(), re.MULTILINE)
    assert found, "tools/moltenvk-build.sh names its patch level"
    return f"{pinned_commit()}+{found.group(1)}"


def built(root: Path, commit: str) -> Path:
    """A stand-in for what the build leaves in <dir>/lib."""
    lib = root / "moltenvk" / "lib"
    lib.mkdir(parents=True)
    (lib / "libMoltenVK.dylib").write_text("driver\n")
    (lib / "MOLTENVK_REV").write_text(commit + "\n")
    return lib.parent


class BuildTests(unittest.TestCase):
    def test_a_commit_already_built_is_not_built_again(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            directory = built(Path(root), pinned_stamp())
            done = subprocess.run([str(BUILD), str(directory)], capture_output=True, text=True, check=False)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertIn("already built", done.stdout)
            self.assertEqual(sorted(p.name for p in directory.iterdir()), ["lib"])

    def assert_built_again(self, stamp: str) -> None:
        with tempfile.TemporaryDirectory() as root:
            directory = built(Path(root), stamp)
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
            self.assertNotIn("already built", done.stdout)

    def test_another_commit_s_build_is_not_taken_for_the_pinned_one(self) -> None:
        self.assert_built_again("0" * 40)

    def test_the_pinned_commit_built_without_the_patches_is_built_again(self) -> None:
        # A driver built before the patches existed records the bare commit.
        self.assert_built_again(pinned_commit())

    def test_vertex_positions_are_made_invariant(self) -> None:
        # Without it a depth pre-pass and the colour pass after it disagree on
        # depth, and palm trunks lose pixels in blocks
        # (docs/FOLIAGE_DEPTH_MEASUREMENT_2026-12-01.md).
        patch = (PATCHES / "invariant-position.patch").read_text()
        self.assertIn("+++ b/MoltenVKShaderConverter/MoltenVKShaderConverter/SPIRVToMSLConverter.cpp", patch)
        self.assertIn("DecorationInvariant", patch)
        # Caches converted without it carry another pipeline cache UUID.
        self.assertIn("+++ b/MoltenVK/MoltenVK/GPUObjects/MVKDevice.mm", patch)
        self.assertIn("mtlFeatures |= 1 << 1;", patch)

    def test_shader_write_waits_for_a_first_storage_binding(self) -> None:
        # ShaderWrite costs Apple's lossless compression; the game gives most
        # of its full-screen targets the storage usage and writes one of them
        # (docs/LOSSLESS_COMPRESSION_MEASUREMENT_2026-12-01.md).
        patch = (PATCHES / "shader-write-on-first-storage-use.patch").read_text()
        self.assertIn("+++ b/MoltenVK/MoltenVK/GPUObjects/MVKImage.mm", patch)
        self.assertIn("+\t\tmvkDisableFlags(mtlUsage, MTLTextureUsageShaderWrite);", patch)
        # Render targets only: a weapon's finish, painted once through storage
        # into a texture that is none, flashed black when it was deferred too
        # (docs/SKIN_FLICKER_MEASUREMENT_2026-12-15.md).
        self.assertIn(
            "+\t\t\t\t\t\t\tmvkIsAnyFlagEnabled(getCombinedUsage(), VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT) && _mipLevels == 1 &&",
            patch,
        )
        # The descriptor write that binds an image as storage gives it ShaderWrite first.
        self.assertIn("+++ b/MoltenVK/MoltenVK/GPUObjects/MVKDescriptorSet.mm", patch)
        self.assertIn("view->getImage()->ensureShaderWrite();", patch)
        # The device is idle before the copy, and the old texture is kept.
        self.assertIn("+\t_device->waitIdle();", patch)
        self.assertIn("_retiredMTLTextures.push_back(old);", patch)
        self.assertIn("MVK_CONFIG_DEFER_SHADER_WRITE", patch)
        # The patches apply in name order; this one must sort between the other two.
        names = sorted(p.name for p in PATCHES.glob("*.patch"))
        self.assertEqual(
            names,
            [
                "invariant-position.patch",
                "merge-renderings.patch",
                "pass-indirect-counts-ahead.patch",
                "shader-conversion-cache.patch",
                "shader-write-on-first-storage-use.patch",
                "submit-in-parts.patch",
                "submit-short-parts.patch",
                "zero-new-render-targets.patch",
            ],
        )

    def test_a_rendering_goes_on_in_the_pass_of_the_one_before(self) -> None:
        # Each Metal render pass costs an Apple GPU a fixed time, and the game
        # draws its interface through dozens of short renderings in a row
        # (docs/RENDER_PASS_MERGE_MEASUREMENT_2026-12-21.md).
        patch = (PATCHES / "merge-renderings.patch").read_text()
        self.assertIn("+++ b/MoltenVK/MoltenVK/Commands/MVKCommandBuffer.mm", patch)
        # The end of a rendering leaves the pass open only for one that can go on in it.
        self.assertIn("+\t\tgetNextMergeableRendering(rendCmd, _pRenderingInfo)) {", patch)
        # The same views, none of them cleared or resolved.
        self.assertIn("+\tif (firstView != secondView) { return false; }", patch)
        self.assertIn("+\t\t\tpSecond->loadOp != VK_ATTACHMENT_LOAD_OP_CLEAR);", patch)
        # Nothing between the two but state for later draws and barriers of other images.
        self.assertIn(
            "+\t\tif ( !(cmd->isRenderingStateOnly() || cmd->isImageBarrierApartFrom(pRenderingInfo)) ) { return nullptr; }",
            patch,
        )
        # The pass is large enough for every render area it will see, and scissors follow the area.
        self.assertIn("+\t\t_mergedRenderingReach = getMergedRenderingReach(rendCmd, pRenderingInfo);", patch)
        self.assertIn("MVKMetalRenderEncoderStateFlag::ScissorDirty", patch)
        # Whatever ends the open pass first gives it the store actions the deferred end owed.
        self.assertIn("+\tif (_isBetweenMergedRenderings) {\n+\t\t_isBetweenMergedRenderings = false;\n+\t\tencodeStoreActions();", patch)
        # Only where passes cost what they do on Apple GPUs, and with a way back.
        self.assertIn("getMetalFeatures().tileBasedDeferredRendering", patch)
        self.assertIn("MVK_CONFIG_MERGE_RENDERINGS", patch)

    def test_an_indirect_count_is_converted_before_the_pass_begins(self) -> None:
        # At the draw, the conversion ends the Metal render pass and begins
        # another: seventeen of a frame's 113 Metal passes in the game
        # (docs/INDIRECT_COUNT_MEASUREMENT_2026-12-22.md).
        patch = (PATCHES / "pass-indirect-counts-ahead.patch").read_text()
        self.assertIn("+++ b/MoltenVK/MoltenVK/Commands/MVKCmdDraw.mm", patch)
        # The beginning of a rendering lets the commands it can see encode ahead of the pass,
        # through the renderings that will go on in the same pass.
        self.assertIn("+\t\tencodeAheadOfRenderings(rendCmd, pRenderingInfo);", patch)
        self.assertIn(
            "+\t\tfor (cmd = cmd->_next; cmd && !cmd->isEndRendering(); cmd = cmd->_next) { cmd->encodeAheadOfRendering(this); }",
            patch,
        )
        self.assertIn("+\t\tcmd = cmd ? getNextMergeableRendering(cmd, pRenderingInfo) : nullptr;", patch)
        # Both draws with a count convert there, without a render pass to end or begin again.
        self.assertIn("+void MVKCmdDrawIndirect::encodeAheadOfRendering(MVKCommandEncoder* cmdEncoder) {", patch)
        self.assertIn("+void MVKCmdDrawIndexedIndirect::encodeAheadOfRendering(MVKCommandEncoder* cmdEncoder) {", patch)
        self.assertIn("+\tif (isInRendering) { cmdEncoder->encodeStoreActions(true); }", patch)
        self.assertIn(
            "+\tif (isInRendering) { cmdEncoder->beginMetalRenderPass(kMVKCommandUseRestartSubpass); }", patch
        )
        # The draw uses what was converted for it, and converts as before if nothing was.
        self.assertIn("+\t\tauto* convertedBuffer = cmdEncoder->getIndirectCountConversion(this);", patch)
        self.assertIn("+\t\tif ( !convertedBuffer ) {", patch)
        # The conversions of one pass do not outlive it, and there is a way back.
        self.assertIn("+\t_indirectCountConversions.clear();", patch)
        self.assertIn("MVK_CONFIG_INDIRECT_COUNTS_AHEAD", patch)

    def test_a_submission_is_committed_in_parts(self) -> None:
        # One Metal command buffer for a frame keeps the GPU waiting while the
        # frame is encoded, and after eighty render passes that each depend on
        # the one before, Apple's driver idles the GPU for most of a millisecond
        # (docs/COMMAND_BUFFER_PARTS_MEASUREMENT_2026-12-22.md).
        patch = (PATCHES / "submit-in-parts.patch").read_text()
        self.assertIn("+++ b/MoltenVK/MoltenVK/GPUObjects/MVKQueue.mm", patch)
        # Between command buffers only, never after the last, and once enough passes are encoded.
        self.assertIn("+\t\t_cmdBuffers[i].commandBuffer->submit(this, &_encodingContext);", patch)
        self.assertIn(
            "+\t\tif (commitAfter && i + 1 < cbCnt && _activeMTLCommandBuffer"
            " && _encodingContext.mtlRenderPassCount >= commitAfter) {\n"
            "+\t\t\tcommitActiveMTLCommandBuffer();",
            patch,
        )
        # The passes counted are those of the Metal command buffer being filled.
        self.assertIn("+\t_pEncodingContext->mtlRenderPassCount++;", patch)
        self.assertIn(
            " \t_activeMTLCommandBuffer = nil;\n+\t_encodingContext.mtlRenderPassCount = 0;", patch
        )
        # Eight passes unless the environment says otherwise; zero commits once, as before.
        self.assertIn('+\t\tif ( !(cfg && cfg[0]) ) { return 8u; }', patch)
        self.assertIn("MVK_CONFIG_COMMIT_AFTER_RENDER_PASSES", patch)
        # It changes the same files as the patches before it and applies after them.
        names = sorted(p.name for p in PATCHES.glob("*.patch"))
        self.assertGreater(names.index("submit-in-parts.patch"), names.index("merge-renderings.patch"))
        self.assertGreater(
            names.index("submit-in-parts.patch"), names.index("pass-indirect-counts-ahead.patch")
        )

    def test_a_long_command_buffer_reaches_metal_as_short_ones_together(self) -> None:
        # Apple's driver idles the GPU after eighty render passes in a row in
        # one Metal command buffer, and the game draws its interface in a
        # command buffer of a hundred to two hundred
        # (docs/SHORT_COMMAND_BUFFERS_MEASUREMENT_2026-12-23.md).
        patch = (PATCHES / "submit-short-parts.patch").read_text()
        self.assertIn("+++ b/MoltenVK/MoltenVK/Commands/MVKCommandBuffer.mm", patch)
        self.assertIn("+++ b/MoltenVK/MoltenVK/GPUObjects/MVKQueue.mm", patch)
        # Before a rendering that begins a Metal pass of its own, never inside a suspended one.
        self.assertIn("+\t\tif ( !isResumingSuspended ) { beginNextMTLCommandBufferIfDue(); }", patch)
        # The part that ends is held, not committed.
        self.assertIn("+\t_cmdBuffSubmit->commitActiveMTLCommandBuffer(false, true);", patch)
        self.assertIn(
            "+\tif (hold && mtlCmdBuff) {\n+\t\t_heldMTLCommandBuffers.push_back(mtlCmdBuff);\n+\t\treturn rslt;",
            patch,
        )
        # The held parts are committed after the part that follows them, the last first:
        # committed first to last, a part was on the GPU before the next arrived, and
        # frames came out damaged.
        commit_active = patch.index(" \t[mtlCmdBuff commit];")
        commit_held = patch.index(
            "+\tfor (size_t i = heldMTLCmdBuffs.size(); i > 0; i--) {\n+\t\t[heldMTLCmdBuffs[i - 1] commit];"
        )
        self.assertLess(commit_active, commit_held)
        self.assertEqual(patch.count(" commit];"), 2)
        # A command buffer that left parts held is committed with them when it is encoded.
        self.assertIn(
            "+\t\t\t(_encodingContext.mtlRenderPassCount >= commitAfter || !_heldMTLCommandBuffers.empty())) {",
            patch,
        )
        # No more are held than a quarter of what the queue allows at a time.
        self.assertIn(
            "_heldMTLCommandBuffers.size() >= getMVKConfig().maxActiveMetalCommandBuffersPerQueue / 4) { return; }",
            patch,
        )
        # Not where a query's results or a timestamp would reach across parts.
        self.assertIn("+\tif (_cmdBuffer->_hasStageCounterTimestampCommand) { return; }", patch)
        self.assertIn("+\tif ( !_occlusionQueryState.isIdle() ) { return; }", patch)
        # The temporary buffers of the command buffer go back when its last part is done.
        self.assertIn("+\t\t_tempMTLBufferAllocations.push_back(mtlBuffAlloc);", patch)
        self.assertIn("+\treturnTempMTLBufferAllocations();", patch)
        # Thirty-two passes unless the environment says otherwise; zero never splits.
        self.assertIn("+\t\tif ( !(cfg && cfg[0]) ) { return 32u; }", patch)
        self.assertIn("MVK_CONFIG_SPLIT_AFTER_RENDER_PASSES", patch)
        # It changes what the patch that commits between command buffers added.
        names = sorted(p.name for p in PATCHES.glob("*.patch"))
        self.assertGreater(names.index("submit-short-parts.patch"), names.index("submit-in-parts.patch"))

    def test_a_conversion_of_a_shader_is_kept_in_a_file(self) -> None:
        # The host creates the game's pipelines without a VkPipelineCache, so
        # MoltenVK converted every shader to MSL again in every run, about 5 ms
        # each while a thread of the game waits
        # (docs/SHADER_CONVERSION_CACHE_MEASUREMENT_2026-12-22.md).
        patch = (PATCHES / "shader-conversion-cache.patch").read_text()
        self.assertIn("+++ b/MoltenVK/MoltenVK/GPUObjects/MVKShaderModule.mm", patch)
        self.assertIn("+++ b/MoltenVK/MoltenVK/GPUObjects/MVKPipeline.mm", patch)
        # Only where the environment names a directory, by an absolute path.
        self.assertIn('+\t\tconst char* parent = getenv("MVK_CONFIG_SHADER_CONVERSION_CACHE_DIR");', patch)
        self.assertIn("+\t\tif ( !(parent && parent[0] == '/') || uuid.empty() ) { return string(); }", patch)
        # A file read stands for the conversion; a conversion made is written.
        self.assertIn(
            "+\tif (isKept && mvkShaderConversionCacheLoad(keptPath, keptDigest, *pShaderConfig, conversionResult))"
            " { return true; }",
            patch,
        )
        self.assertIn(
            "+\tif (isKept && wasConverted) {"
            " mvkShaderConversionCacheStore(keptPath, keptDigest, *pShaderConfig, conversionResult); }",
            patch,
        )
        # Shader dumps and debug logging get the conversion itself.
        self.assertIn("+\tbool isKept = !shouldLogCode && !(dumpDir && *dumpDir) &&", patch)
        # The file answers for one SPIR-V and one configuration, by its digest.
        self.assertIn("+\tCC_SHA256(configBytes.data(), (CC_LONG)configBytes.size(), digest);", patch)
        self.assertIn("+\t\tif (keptDigest != configDigest) { return false; }", patch)
        # A file cut short is not read: the mark is at both ends.
        self.assertEqual(patch.count("if (magic != kMVKShaderConversionFileMagic) { return false; }"), 2)
        # What a conversion leaves in the configuration comes back with the file.
        self.assertIn("shaderConfig.resourceBindings[i].outIsUsedByShader = resourcesUsed[i] != 0;", patch)
        # Written under another name and renamed: a reader finds a whole file or none.
        self.assertIn("+\t\tif ( !written || rename(tmp.c_str(), path.c_str()) != 0 ) { unlink(tmp.c_str()); }", patch)
        # Each build of the library keeps its own, and removes what other builds kept.
        self.assertIn("+\t\tif (cmd->cmd == LC_UUID) {", patch)
        self.assertIn("+\t\tthread(mvkRemoveOtherShaderConversions, string(parent), uuid).detach();", patch)
        # No other patch changes these files, so it applies wherever its name sorts.
        for other in PATCHES.glob("*.patch"):
            if other.name != "shader-conversion-cache.patch":
                text = other.read_text()
                self.assertNotIn("GPUObjects/MVKShaderModule.", text, other.name)
                self.assertNotIn("GPUObjects/MVKPipeline.", text, other.name)

    def test_new_render_targets_are_cleared_to_zero(self) -> None:
        # An Apple GPU hands out a new texture holding magenta (NaN in float
        # formats); with FSR on the game samples past what it renders and drew a
        # magenta edge (docs/FSR_EDGE_MEASUREMENT_2026-12-01.md).
        patch = (PATCHES / "zero-new-render-targets.patch").read_text()
        self.assertIn("+++ b/MoltenVK/MoltenVK/GPUObjects/MVKImage.mm", patch)
        self.assertIn("+static void mvkZeroNewRenderTarget(", patch)
        self.assertIn("+\t\t[mtlCmdBuff waitUntilCompleted];", patch)
        # Only the textures Metal allocates for the image itself, never one in a heap.
        self.assertIn("+            mvkZeroNewRenderTarget(tex, _image->getPixelFormats());", patch)
        self.assertEqual(patch.count("mvkZeroNewRenderTarget(tex,"), 1)


class DriverTests(unittest.TestCase):
    def run_helpers(self, root: Path, script: str, **extra: str) -> subprocess.CompletedProcess[str]:
        env = {
            "PATH": os.environ["PATH"],
            "HOME": str(root),
            "CS2METAL_HOME": str(root / "home"),
            "CS2METAL_MOLTENVK_DIR": str(root / "moltenvk"),
            **extra,
        }
        return subprocess.run(
            ["bash", "-euc", f'. "{COMMON}"; {script}'], capture_output=True, text=True, check=False, env=env
        )

    def test_the_installed_driver_has_a_manifest_that_names_it_beside_itself(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            built(Path(root), pinned_stamp())
            done = self.run_helpers(Path(root), "install_driver")
            self.assertEqual(done.returncode, 0, done.stderr)
            installed = Path(root) / "home" / "bin" / "vulkan"
            self.assertEqual(
                sorted(p.name for p in installed.iterdir()),
                ["MOLTENVK_REV", "MoltenVK_icd.json", "libMoltenVK.dylib"],
            )
            self.assertEqual((installed / "MOLTENVK_REV").read_text().strip(), pinned_stamp())
            icd = json.loads((installed / "MoltenVK_icd.json").read_text())["ICD"]
            # A relative path with a slash: the loader takes it from the manifest's directory.
            self.assertEqual(icd["library_path"], "./libMoltenVK.dylib")
            self.assertIs(icd["is_portability_driver"], True)

    def test_a_driver_built_at_another_patch_level_is_not_the_pinned_one(self) -> None:
        # The app was once a step from being packed with the driver of the
        # patch level before: the build was there, and nothing compared it.
        with tempfile.TemporaryDirectory() as root:
            done = self.run_helpers(Path(root), f'pinned_driver "{BUILD}"')
            self.assertEqual((done.returncode, done.stdout.strip()), (0, pinned_stamp()), done.stderr)
            done = self.run_helpers(Path(root), f'driver_is_pinned "{BUILD}"')
            self.assertNotEqual(done.returncode, 0, "no driver is built")
            lib = built(Path(root), f"{pinned_commit()}+0") / "lib"
            done = self.run_helpers(Path(root), f'driver_is_pinned "{BUILD}"')
            self.assertNotEqual(done.returncode, 0, "built at another patch level")
            (lib / "MOLTENVK_REV").write_text(pinned_stamp() + "\n")
            done = self.run_helpers(Path(root), f'driver_is_pinned "{BUILD}"')
            self.assertEqual(done.returncode, 0, done.stderr)
            # A build script that pins nothing vouches for no driver.
            empty = Path(root) / "empty.sh"
            empty.write_text("#!/bin/sh\n")
            done = self.run_helpers(Path(root), f'driver_is_pinned "{empty}"')
            self.assertNotEqual(done.returncode, 0)

    def test_the_app_is_not_packed_with_a_driver_that_is_not_the_pinned_one(self) -> None:
        script = (TOOLS / "package-app.sh").read_text()
        exists = script.index('[ -f "$moltenvk/libMoltenVK.dylib" ] || fail')
        pinned = script.index('driver_is_pinned "$root/tools/moltenvk-build.sh" ||\n    fail ')
        self.assertLess(exists, pinned)
        # Before anything is built or staged.
        self.assertLess(pinned, script.index("cargo build"))

    def test_nothing_is_installed_where_the_driver_is_not_built(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            done = self.run_helpers(Path(root), "install_driver")
            self.assertNotEqual(done.returncode, 0)
            self.assertFalse((Path(root) / "home").exists())

    def test_the_host_is_pointed_at_the_installed_driver(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            built(Path(root), pinned_stamp())
            done = self.run_helpers(Path(root), 'install_driver; use_installed_driver; echo "$VK_DRIVER_FILES"')
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertEqual(done.stdout.strip(), str(Path(root) / "home" / "bin" / "vulkan" / "MoltenVK_icd.json"))

    def test_a_driver_named_in_the_environment_is_kept(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            built(Path(root), pinned_commit())
            for name in ("VK_DRIVER_FILES", "VK_ICD_FILENAMES"):
                done = self.run_helpers(
                    Path(root),
                    'install_driver; use_installed_driver; echo "${VK_DRIVER_FILES:-}|${VK_ICD_FILENAMES:-}"',
                    **{name: "/elsewhere/icd.json"},
                )
                self.assertEqual(done.returncode, 0, done.stderr)
                expected = "/elsewhere/icd.json|" if name == "VK_DRIVER_FILES" else "|/elsewhere/icd.json"
                self.assertEqual(done.stdout.strip(), expected)

    def test_without_a_driver_the_start_is_refused(self) -> None:
        # The host would fall back on the Vulkan SDK's MoltenVK, which draws
        # the game without the colour of its textures.
        with tempfile.TemporaryDirectory() as root:
            done = self.run_helpers(Path(root), "use_installed_driver")
            self.assertNotEqual(done.returncode, 0)


if __name__ == "__main__":
    unittest.main()
