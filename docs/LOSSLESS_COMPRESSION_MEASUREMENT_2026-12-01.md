# Apple's lossless compression of the game's render targets, 1 December 2026

## Status

Measured on 1 December 2026 on the owner's Apple M1 Max, macOS 27.2, with the
native arm64 host and MoltenVK at commit `5189f8de` with the patches of
`tools/moltenvk/`, the owner's video settings (1920 by 1080, two-sample
multisampling, FSR on). Every boot was offline, with `-insecure`, under the
authorization in `AGENTS.md`; the owner's settings and pipeline cache were put
back after each, and each driver kept a pipeline cache of its own. It follows
Recall (https://github.com/AsherJN/recall, version 1.6.7), where keeping
Apple's lossless compression on render targets that Overwatch marks
shader-writable but never writes so cut about a fifth of the GPU time. Not
edited after the fact.

## Questions

1. With which usages and formats does the game create its images, and which
   of its render targets does MoltenVK give a usage that may cost the
   compression?
2. Does `MTLTextureUsagePixelFormatView`, or `ShaderWrite`, turn the lossless
   compression off on this GPU?
3. Does keeping it on change the GPU time of a frame?

## Method

- **The game's images.** The Vulkan trace (`CS2METAL_VULKAN_TRACE=1`) logs
  each kind of image the game creates and each kind of view
  (`crates/cs2metal-linux/src/image_trace.rs`), and which images descriptor
  update templates bind as storage images.
- **Metal alone.** `tools/metal-compression/main.swift` makes a 1920 by 1080
  target four ways (plain, with PixelFormatView, with ShaderWrite, and with
  `allowGPUOptimizedContents` off, which has no compression at all) and reads
  each one's `allocatedSize`, which counts the compression's metadata, and the
  GPU time of passes that write and read it, interleaved.
- **The game.** GPU time a frame at the fixed view of
  `docs/GPU_TIME_MEASUREMENT_2026-12-01.md`, alternating boots of the pinned
  driver and of builds with the usage taken away (an experiment switched on by
  environment variables), then of the patch.

## Results

### The game's targets

| Image (Vulkan format, size) | Usage | What MoltenVK gives it |
| --- | --- | --- |
| D32 S8 (130), 1920x1080, two samples and one | depth attachment, sampled, transfer | PixelFormatView |
| B8G8R8A8 sRGB (50), 1920x1080, two samples | colour attachment, sampled, transfer; mutable format, no list | PixelFormatView |
| R8G8B8A8 sRGB (43), 1920x1080 and 960x540 | mutable, listed with its linear twin | nothing that costs |
| R16G16B16A16F, R32F, R32G32F, R32G32B32A32F, R16G16F, B10G11R11 (97, 100, 103, 109, 83, 122), 1920x1080 and 960x540 | storage among others | ShaderWrite |

- The views the game takes of the colour targets change only between sRGB and
  linear; of the depth target, depth alone and depth with stencil, never
  stencil alone. (CONFIRMED)
- **Of the storage targets, one is bound as a storage image**: B10G11R11 at
  1920x1080; besides it two small ones (R32F 1024x1024, R8G8B8A8 32x32).
  The others are never bound so. (CONFIRMED for this view)

### Metal alone

| Format | plain | PixelFormatView | ShaderWrite | no compression |
| --- | --- | --- | --- | --- |
| D32 S8 | 10,829,824 B | 10,829,824 B | 10,829,824 B | 10,567,680 B |
| D32 | 8,486,912 B | 8,486,912 B | 8,486,912 B | 8,355,840 B |
| RGBA16F, RG11B10F, RGBA8, BGRA8 sRGB | 128 KiB more than without compression | as without | as without | |

- **On this GPU PixelFormatView and ShaderWrite turn the compression off for
  colour formats, not for depth formats.** (CONFIRMED by the allocations)
- The passes of the test took the same time all four ways: the test does not
  load memory enough to show it. (not shown either way)

### The game

| Boot, in order | Driver | GPU a present (range of its 15 reports) |
| --- | --- | --- |
| 1 | pinned | 7.00 ms (6.94 to 7.08) |
| 2 | no ShaderWrite on the four storage formats never bound, no PixelFormatView on the sRGB target | 6.53 ms (6.47 to 6.58) |
| 3 | same | 6.51 ms (6.48 to 6.53) |
| 4 | pinned | 6.95 ms (6.84 to 7.09) |
| 5 | no ShaderWrite only | 6.46 ms (6.38 to 6.53) |
| 6 | no PixelFormatView only | 6.95 ms (6.88 to 7.00) |
| 7 | pinned | 6.99 ms (6.95 to 7.02) |
| 8 | the patch, `shader-write-on-first-storage-use.patch` | 6.48 ms (6.43 to 6.54) |
| 9 | the patch | 6.53 ms (6.48 to 6.58) |
| 10 | pinned | 6.95 ms (6.90 to 7.00) |

- **ShaderWrite on targets the game never writes as storage costs 7% of the
  GPU time of a frame**: 6.95 to 7.00 ms with it in four boots, 6.46 to 6.53
  ms without in five, no boot of one inside the other's range. The
  PixelFormatView of the sRGB target costs nothing measurable. (CONFIRMED)
- **The patch keeps the gain**: 143.4 and 144.2 presents a second with the
  pinned driver, 154.6 and 153.7 with the patch, at the same view. It gave
  three images ShaderWrite at their first storage binding, the three the trace
  names, and nothing else. (CONFIRMED)
- **The picture is the same**: two captures of the same driver differ by 3.6
  levels on average (the weapon's idle motion), the pinned driver and the patch
  by 3.7; the palms of `de_mirage`, a known test of depth, show no blocks.
  (CONFIRMED)

## Interpretation

- Item 1 of the ideas taken from Recall holds here, through a different usage
  than the one first suspected: not the depth target's PixelFormatView, which
  keeps its compression on this GPU, but the storage usage the game gives most
  of its full-screen targets.
- Its implementation is `tools/moltenvk/shader-write-on-first-storage-use.patch`
  ([decision](SHADER_WRITE_DEFERRAL_DECISION.md)).
