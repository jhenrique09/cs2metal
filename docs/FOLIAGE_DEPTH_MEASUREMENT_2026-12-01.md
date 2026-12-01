# Dark blocks on palm trunks and leaves, 1 December 2026

## Status

Measured on 1 December 2026 on the owner's Apple M1 Max, macOS 27.2, with the
native arm64 host and the owner's video settings: a full screen window, 1920
by 1080, two-sample multisampling, shader quality low. Every boot was
offline, with `-insecure`, under the authorization in `AGENTS.md`. It follows
the owner's report of 30 November 2026: at the counter-terrorists' spawn of
`de_mirage`, palm trunks and leaves have dark spots that flicker and move as
if the leaves were moving, and a trunk looks spattered with dark blocks. Not
edited after the fact.

## Questions

1. What draws the dark blocks: the shadows of the foliage, a disagreement on
   depth between two passes, or multisampling?
2. Is it the game's own look, or the driver's doing?

## Method

- **Boots.** Each boot loaded `de_mirage` (`+map`), joined the
  counter-terrorists through the engine's remote console (`-netconport`, on a
  listen server with cheats on), hid the HUD and the view model
  (`cl_drawhud 0`, `r_drawviewmodel 0`), and waited for the pipelines compiled
  on first sight. The spawn is one of five and cannot be chosen from the
  remote console, so the boots looked at the trees from three places.
- **Bursts.** Eight captures in a row, in five states: wind live; time nearly
  stopped (`host_timescale 0.001`), which stops the wind; then, still
  stopped, without shadows (`r_shadows 0`), without shadow casting
  (`lb_enable_shadow_casting 0`), and without lighting (`mat_fullbright 1`).
  The last boot captured the game's window rather than the display, after a
  notification drawn over the display had covered part of a trunk in one
  boot.
- **What was read.** Per pixel, the range of luma over the eight frames.
  With time stopped, a still picture changes by the display's noise only
  (about seven levels on average); a pixel that changes by more than 48
  levels, or falls more than 48 below its own median in some frame, is a
  flicker. Read over boxes around the palms and the trunks.
- **Drivers.** MoltenVK at commit `5189f8de` as `tools/moltenvk-build.sh`
  builds it; the same with `MVK_CONFIG_FAST_MATH_ENABLED=0`; KosmicKrisp built
  for x86-64 (`spikes/kosmickrisp-x86_64`), on the Rosetta host, with the
  settings file given its device id so that the game kept the owner's
  settings; and MoltenVK `5189f8de` with the patch
  `tools/moltenvk/invariant-position.patch`.
- **Kept the same.** The owner's settings file and pipeline cache were put
  back after every boot.
- **Shaders read without the game.** The SPIR-V modules of the pipeline record
  the shader cache keeps (`~/cs2-metal/data/pipelines`) were decoded and their
  decorations counted.

## Results

### The picture

- **The dark blocks are pixels the colour pass never wrote.** On a trunk,
  rectangles of the size of the GPU's tiles are black, or striped with the
  diagonal bands of two depths fighting, or clean, and which is which changes
  from frame to frame with the wind stopped. (CONFIRMED)
- **They are not shadows.** They stay without shadows, without shadow
  casting, and without lighting at all: in the boot that faced the largest
  trunk, 9.8% of its pixels were near black on average with shadows, 7.7%
  without, and 28.7% without lighting. (CONFIRMED)
- **Fast math is not the cause.** With `MVK_CONFIG_FAST_MATH_ENABLED=0` the
  trunk was as spattered as with it. (CONFIRMED)
- **KosmicKrisp draws them too.** Behind the same fence post, the same trunk
  had black patches that changed from frame to frame. Both drivers draw
  through Metal. (CONFIRMED)

| Boot | Box | Range over 48 | Fell over 48 below its median |
| --- | --- | --- | --- |
| MoltenVK `5189f8de` | palms | 0.67% | 0.30% |
| KosmicKrisp, x86-64 | palms | 1.93% | 1.09% |
| MoltenVK, fast math off | palms | 2.42% | 1.46% |
| MoltenVK, fast math off | the large trunk | 42.0% | 23.6% |
| MoltenVK with the patch | palms | 0.022% | 0.004% |
| MoltenVK with the patch | a trunk | 0.036% | 0.003% |

Time stopped, with lighting. The boxes are not the same pixels from boot to
boot, since the spawn was not; what compares is the order of magnitude.

- **With the patch the trees are still.** In the boot with the patched driver
  fewer than one pixel in twenty thousand of the palms and the trunk fell
  dark in any frame, against one in a hundred to one in four without it, and
  in the map of per-pixel change the trees no longer stand out from the
  walls. (CONFIRMED)

### The shaders

- **No vertex shader of the game marks its position invariant.** Of 6,888
  modules in the record, 1,190 are vertex shaders; 1,183 write the position
  through a plain variable, none decorated `Invariant`, and none asks for any
  floating-point execution mode. (CONFIRMED)
- **MoltenVK then compiles them without `preserveInvariance`.** It turns
  Metal's option on only for a shader whose position is decorated invariant
  (`MVKDevice::getMTLCompileOptions`, `isPositionInvariant` from
  SPIRV-Cross). (CONFIRMED, from its source)

## Interpretation

- **The defect is a depth disagreement between two passes.** The game lays
  down the depth of the trees in one pass and draws their colour in another
  that keeps only pixels at the depth already there. Two pipelines with two
  vertex functions computing the same position can, in Metal, round it
  differently unless the position is invariant; the colour pass then fails
  its depth test in places, and the tile-relative depth setup of Apple's GPU
  makes those places tile-shaped blocks. The wind moves the vertices, and
  with them the blocks. (INFERRED from the results above; the passes
  themselves were not captured)
- **It is not the game's look.** It is common to the two Metal drivers and
  gone when the position is made invariant. Whether the game relies on its
  drivers to compute one position the same way in two pipelines, which Vulkan
  does not promise without the decoration, or the driver compiles the two
  vertex functions differently, was not settled. (INFERRED)
- **The fix belongs in the driver build.** `tools/moltenvk/invariant-position.patch`
  marks the position of every vertex shader invariant before SPIRV-Cross
  converts it, which also turns `preserveInvariance` on, and sets a bit of the
  pipeline cache UUID so that caches converted without it are not taken. All
  718 graphics pipelines and 14 compute pipelines of the record compiled
  through it with no error (`fossilize-replay`). (CONFIRMED)
- **Not measured: what it costs in frames.** Invariance limits how the
  compiler may rearrange the position's arithmetic only. One boot does not
  tell; a series in a match would. (OPEN)
- **What the change costs once:** the new UUID makes the game build its
  pipeline cache again at the first start (CONFIRMED: the patched boot's log
  reported the mismatch), and the shader cache step, which records the
  driver it prepared Metal's cache for, prepares it again (INFERRED).
