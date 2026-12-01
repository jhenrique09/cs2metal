# A magenta edge with FSR on, 1 December 2026

## Status

Measured on 1 December 2026 on the owner's Apple M1 Max, macOS 27.2, with the
native arm64 host, MoltenVK at commit `5189f8de` with the patches of
`tools/moltenvk/`, and the owner's video settings: a full screen window, 1920
by 1080, two-sample multisampling, FSR on (`videocfg_fsr_detail` 2). Every
boot was offline, with `-insecure`, on `de_mirage`, under the authorization
in `AGENTS.md`; the owner's settings file and pipeline cache were put back
after each. It follows the owner's report of the same day: a purple border
that does not go away. Not edited after the fact.

## Questions

1. What is the border, and when does it appear?
2. Which pass draws it, and why only here?

## Method

- **Captures.** The game's window, after joining a team with the HUD hidden.
  Read per pixel along the last row and the last column.
- **Settings and switches.** One boot each with FSR off, multisampling off,
  another FSR level, the asynchronous pipelines off, MoltenVK's heaps off,
  fast math off, and `r_vulkan_accurate_renderarea 0` from the command line.
- **Diagnostic drivers.** Builds of the same MoltenVK that wrote, for one
  frame, the rows of each render pass's first colour attachment to files, or
  the value of one texel outside the part of the texture the game renders,
  each time it changed, from the first frame on; one that logged every clear
  that was not to zero. None of them is kept.
- **Comparison.** Captures of 1 December 2026 with KosmicKrisp and the same
  settings (`docs/FOLIAGE_DEPTH_MEASUREMENT_2026-12-01.md`).

## Results

- **The border is the last row and the last column of the picture**: the
  bottom row magenta, the two above it fading, the right column tinted. Its
  brightness follows the scene's. Captures of 30 November 2026 have it too, in
  a darker scene. (CONFIRMED)
- **Only with FSR on, and only on MoltenVK.** FSR off: none. Multisampling
  off, another FSR level, asynchronous pipelines off, heaps off, fast math
  off, or the render area option: still there. KosmicKrisp: none. (CONFIRMED)
- **With FSR on the game renders into the top-left part of full-size
  targets**: 1286 by 723 of 1920 by 1080, and of its bloom targets, 321 by 180
  of 480 by 270 and 643 by 361 of 960 by 540, each pass's render area being
  that part. (CONFIRMED from the diagnostic driver)
- **The game samples its bloom a little past that part.** The pass that
  writes the low-resolution picture before FSR scales it up reads the bloom
  targets as if they held 321.5 by 180.75 and 643 by 361.5 texels, so its last
  row and column take some of the texels just outside. (INFERRED from the
  sizes and the row the colour first goes wrong in)
- **Outside that part, a new texture holds magenta.** The texel outside the
  rendered part read magenta in eight-bit formats (`ff00ffff`) and NaN, zero,
  NaN in the packed float format from the first frame a texture was used, and
  no clear to a colour other than zero was ever encoded. An Apple GPU leaves
  new textures so; on the platforms the game is made for, new memory is
  zeroed. (CONFIRMED)
- **Cleared to zero when Metal allocates them, the targets give no border.**
  With every render target MoltenVK allocates for an image of its own cleared
  once to zero before it is used, the last row and column have the colour of
  the scene in four boots. It took 140 clears, 91 ms in all, nearly all of
  them while the map loaded. The targets that mattered are of that kind; the
  6,214 textures placed in heaps are the game's assets. (CONFIRMED)

## Interpretation

- The game relies on what Vulkan leaves undefined, the contents of a new
  image, being what the Linux drivers give it: zeros. A driver patch matches
  that, `tools/moltenvk/zero-new-render-targets.patch`; textures in heaps are
  left alone, as the app manages that memory and may alias it.
- One of the validation boots ended with a fault in a guest thread as the game
  quit, after its captures; the next boot of the same driver quit cleanly, as
  did both earlier boots that cleared the same textures. Faults of that kind
  were seen at quit before this patch. (OPEN, watched)

## Open

- Other effects that sample past their part of a target may have drawn the
  same pattern elsewhere; none other was seen.
