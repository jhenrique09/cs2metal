# Weapon finishes drawn black, 15 December 2026

## Status

Measured on 15 and 16 December 2026 on the owner's Apple M1 Max, macOS 27.2,
with the native arm64 host of version 0.1.17 and MoltenVK at commit `5189f8de`
with the patches of `tools/moltenvk/`. Every boot was offline, with
`-insecure`, under the authorization in `AGENTS.md`; the owner's settings and
caches were put back afterwards. It answers the owner's report of 15 December
2026 that some weapons' finishes flash black, in the hand, on other players,
and on the ground, and explains issue #6, where the same was reported and
thought mended by an update of the game. Not edited after the fact.

## Questions

1. What makes a finish flash black?
2. Does anything else of the project's draw a finish black?
3. What does the remedy cost?

## Method

- **The finishes.** The game's own console command for looking at an item
  (`csgo_econ_action_preview`), given an item made up for the test, shows any
  finish in the main menu, with no inventory. Six of them, each captured ten
  times, four seconds after it was asked for.
- **The driver alone.** A small Vulkan program fills an image with the storage
  usage, in memory of its own, through a storage descriptor, and reads it
  through descriptor sets written before that binding and after it.
- **Cold caches.** A copy of the host in a bundle with an identifier of its own
  has a Metal cache of its own, emptied before a boot; the game's pipeline
  cache was set aside for the boot.
- **The frame rate.** Presents in ten seconds at a still view of `de_mirage`
  (`setpos`, `setang`, time nearly stopped), no limit on the frame rate,
  alternating boots. The first report of each boot covers the change of view
  and is left out.
- **What is not counted.** The first finish of a cold boot is asked for while
  the menu is still loading, and its captures show no weapon; so do the first
  three of boot F.

## Results

### The flashing

| Boot | Driver | Pipelines in the background | Finishes |
| --- | --- | --- | --- |
| A, twice | released | on | four of five black, right on a capture now and then |
| B | released, `MVK_CONFIG_DEFER_SHADER_WRITE=0` | on | all right and steady |
| C | released | off | flashing |
| D2 | deferral narrowed to render targets | on | all right and steady |
| D3 | deferral narrowed to render targets | off | all right and steady |

- **The project's own driver patch makes finishes flash.** The game paints a
  finish once, into a 2048 by 2048 BC7 texture that has the storage usage and is
  no colour attachment. `shader-write-on-first-storage-use.patch` made it
  without ShaderWrite and put another texture in its place at its first storage
  binding; descriptors written before that kept naming the first one, which
  stays empty. (CONFIRMED: the driver's log names that texture each time a
  finish is painted, and turning the patch off ends it)
- **The driver alone does the same**: 8 of 9 descriptor sets read the empty
  texture with the released patch, none with it off, and none with the narrowed
  patch for an image that is not a colour attachment. (CONFIRMED)
- **The patch's decision expected this to last a frame or so. It lasts as long
  as the game uses the descriptor sets it wrote**, which for a finish is as long
  as the weapon is drawn. A finish flashes because the game goes round several
  sets and only some were written after the change. (the first CONFIRMED by the
  captures, the second INFERRED)

### The finishes that stay black

| Boot, caches emptied, deferral narrowed | Finishes |
| --- | --- |
| E, pipelines in the background | three of the five finishes shown stayed black |
| F, pipelines in the background off | none of the three shown was black; two of them were black in E |
| G, pipelines in the background, traced | three of the five shown stayed black |
| H, twice: pipelines without a depth buffer not left to the background | none black, of the five shown in each |
| I, the same, as committed | none black, of the five shown |

- **A finish whose painting is left out stays black.** A pipeline Metal is still
  compiling leaves its draws out
  ([decision](ASYNC_PIPELINES_DECISION.md)). For what is drawn anew each
  frame that is late; a finish is painted once, so it is lost until the game
  paints it again. (CONFIRMED)
- **What paints textures draws without a depth buffer.** Of 239 pipelines of
  boot G, 77 had neither depth nor stencil. In each of the boots H there were 56,
  made at once, which took 6.2 and 6.0 s in all: 43 of them under 0.1 s, and six
  alike in their formats up to 687 ms each, 2.9 and 2.7 s together. The other
  162, left to the background, took 68 s. (CONFIRMED)

### The cost

| Boot, in order | Driver | Presents in ten seconds |
| --- | --- | --- |
| Q1 | narrowed | 1,395, 1,394 |
| Q2 | deferral off | 1,298, 1,297 |
| Q3 | narrowed | 1,389, 1,398 |
| Q4 | deferral off | 1,293, 1,293 |
| Q5 | released | 1,391, 1,393 |

- **The narrowed patch keeps the whole gain**: 139 presents a second, as the
  released one, against 129 with the deferral off. (CONFIRMED for this view)
- **A first match with every cache empty stops a little longer.** On
  `de_inferno`, one boot each: after joining a team, the presents furthest apart
  were 274 ms with the change and 139 ms without it; while the map loaded, 1.6
  and 1.4 s. (one boot of each, so not more than an indication)

An earlier series of the same view is left out: the player was killed in two of
its boots, and the view changed.

## Not shown

- Finishes in a match, in the hand, on another player, or on the ground: an
  offline session gives only the game's plain weapons. The game paints the
  texture the same way for each (INFERRED).
- Whether something drawn with a depth buffer is also kept by the game, and can
  be lost the same way.
- A colour attachment's descriptors written before its first storage binding
  still name the old texture. The game binds three such images so, as a map
  loads, and no fault was seen from it.

## What it means

- The deferral of ShaderWrite is for colour attachments of one level only
  ([decision](SHADER_WRITE_DEFERRAL_DECISION.md)).
- A pipeline without a depth or stencil buffer is never left to the background
  ([decision](ASYNC_PIPELINES_DECISION.md)).
