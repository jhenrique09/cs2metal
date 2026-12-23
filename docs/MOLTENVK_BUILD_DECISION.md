# Decision: the Vulkan driver is MoltenVK built from a pinned commit

## Status

Accepted on 30 November 2026 by the project owner, who chose it over a switch
to KosmicKrisp after the
[measurement of the same day](TEXTURE_COLOUR_MEASUREMENT_2026-11-30.md), which
followed [issue 6](https://github.com/jhenrique09/cs2metal/issues/6). It changes
one line of the [distribution decision](RELEASE_DISTRIBUTION_DECISION.md), that
the app carries MoltenVK unchanged from the Vulkan SDK, and closes the row "A
newer MoltenVK than the SDK's" of [future work](FUTURE_WORK.md).

## Context

- **The SDK's MoltenVK draws the game without the colour of its textures.**
  Release 1.4.2, the one in LunarG's SDK 1.4.363.1, samples every material's
  colour texture as grey: wood, paint, weapon finishes, stickers, and clothes
  have the colour of the light on them and nothing else. It does so on both
  hosts and at either shader quality, and had done so since the renderer's
  first frame on this project; nobody had seen the game drawn right here to
  tell. (CONFIRMED)
- **MoltenVK's main branch draws it right**, at commit `5189f8de` of 13 October
  2026, and so does KosmicKrisp. (CONFIRMED)
- **There is no release to take.** 1.4.2 is MoltenVK's newest, and on 13
  October 2026 Khronos declared MoltenVK deprecated, maintained by its
  community, and recommends KosmicKrisp on Apple silicon. (CONFIRMED, from
  MoltenVK's README at that commit)
- **KosmicKrisp is the slower driver for this game today**: 44% fewer presents
  than MoltenVK under Rosetta 2 on 27 November 2026
  ([measurement](KOSMICKRISP_X86_64_MEASUREMENT_2026-11-27.md)). MoltenVK's main
  branch was level with 1.4.2
  ([measurement](MOLTENVK_MAIN_AND_SETTINGS_MEASUREMENT_2026-11-28.md)).
  Measured on the native host after this decision, the SDK's KosmicKrisp
  stopped presenting within a minute in three boots of three
  ([measurement](KOSMICKRISP_NATIVE_MEASUREMENT_2026-11-30.md)).
- **Which of the 58 commits between the two mends it was not found.** The
  likeliest is `cbe49791`, which makes a shader converted for one arrangement
  of descriptor sets no longer serve a pipeline with another. (INFERRED)

## Decision

1. The driver is MoltenVK at commit `5189f8de`, built by
   `tools/moltenvk-build.sh` with MoltenVK's own CMake build: for arm64 and
   x86-64, for macOS 12 and later, logging its errors only, with its
   dependencies at the revisions that commit names.
2. `build.sh` builds it and installs it in `~/cs2-metal/bin/vulkan` with a
   manifest for the Vulkan loader. `run.sh` names that manifest in
   `VK_DRIVER_FILES`, unless the environment names a driver already, and
   refuses to start where there is neither.
3. The app carries the arm64 half in place of the SDK's library; the release
   workflow builds it and keeps the built library between runs.
4. The Vulkan SDK stays for what else comes from it: the Vulkan loader, SDL 3,
   and `vulkaninfo`.
5. The pin moves only to a commit, or a release, that a boot of each host has
   shown to draw the textures' colour.
6. Since 1 December 2026 the build applies the patches in `tools/moltenvk/`,
   each with the measurement that called for it, and records the patch level
   beside the commit so that a build without them is made again. The first
   makes the position of every vertex shader invariant: without it the trees
   of `de_mirage` lost pixels in moving blocks
   ([measurement](FOLIAGE_DEPTH_MEASUREMENT_2026-12-01.md)). The second
   clears each render target Metal allocates for an image to zero before its
   first use: an Apple GPU hands out new textures holding magenta, which the
   game drew as a border with FSR on
   ([measurement](FSR_EDGE_MEASUREMENT_2026-12-01.md)).
   The third makes a colour attachment the game gives the storage usage without
   ShaderWrite until it is first bound as a storage image, which keeps Apple's
   lossless compression on the targets the game never writes so
   ([decision](SHADER_WRITE_DEFERRAL_DECISION.md)).
   The fourth, of 21 December 2026, lets a rendering go on in the Metal render
   pass of the one before it when it draws to the same attachments: the game
   makes about 124 renderings a frame, and each pass costs an Apple GPU a
   fixed time ([decision](RENDER_PASS_MERGE_DECISION.md)).
   The fifth, of 22 December 2026, converts the indirect buffer of a draw that
   takes its count from a buffer before the Metal render pass begins, where
   MoltenVK ended the pass at the draw and began another: seventeen of the
   113 passes of a frame ([decision](INDIRECT_COUNT_DECISION.md)).
   The sixth, of the same day, commits the Metal command buffer of a
   submission in parts as its command buffers are encoded, so that the GPU
   starts on a frame while the rest of it is encoded and no part holds eighty
   render passes in a row, after which Apple's driver idles the GPU
   ([decision](COMMAND_BUFFER_PARTS_DECISION.md)).
   The seventh, of the same day, keeps each conversion of a shader to Metal
   Shading Language in a file and reads it in later runs, where the driver
   converted every shader again in every run, about 5 ms each while a thread
   of the game waited ([decision](SHADER_CONVERSION_CACHE_DECISION.md)).
   The eighth, of 23 December 2026, encodes a command buffer of the game
   that becomes a long run of render passes into Metal command buffers of 32
   and commits them together, the last first: the game draws its interface in
   one command buffer of a hundred to two hundred passes, which the sixth
   patch left whole ([decision](SHORT_COMMAND_BUFFERS_DECISION.md)).

## Consequences

- A build from a checkout needs CMake and Ninja, and a few minutes more the
  first time. The app needs nothing new.
- The game's pipeline cache made with 1.4.2 is not taken by the new driver: the
  first start after the change builds it again, with the stutters of a first
  match.
- The host started by hand, with no `VK_DRIVER_FILES`, still falls back on the
  SDK's MoltenVK, grey textures and all. Tests and diagnostics that start it so
  must name the driver.
- The project carries a driver it builds itself, from a commit between
  releases of a project its steward has deprecated. The way out is KosmicKrisp,
  once it presents as many frames, or an SDK whose MoltenVK draws the game
  right.
- `launcher/THIRD_PARTY.md` names the commit and the libraries MoltenVK links,
  and the app carries MoltenVK's licence.
