# The game drawn without its textures' colour, 30 November 2026

## Status

Measured on 30 November 2026 on the owner's Apple M1 Max, macOS 27.2, the game
build of that day, with the owner's video settings: a full screen window, 1920
by 1080, two-sample multisampling, shader quality low. Every boot was offline,
with `-insecure`, under the authorization in `AGENTS.md`. It follows
[issue 6](https://github.com/jhenrique09/cs2metal/issues/6), reported from an
M4 Pro on the app's release 0.1.4, and is the evidence of the
[decision](MOLTENVK_BUILD_DECISION.md) to build the driver from a pinned commit.
Not edited after the fact.

## Questions

1. Is the report's picture, a weapon finish and its stickers in white, black,
   and silver, this host's doing, the driver's, or the video settings'?
2. Which driver draws the game right?

## Method

- **Boots.** Each boot loaded `de_mirage` (`+map`), joined the
  counter-terrorists and took an AK-47 through the engine's own remote console
  (`-netconport`, on a listen server with cheats on), and captured the display.
  Some then set `mat_fullbright 1`, which draws materials without lighting, and
  captured again.
- **What was read from a capture.** The AK-47's wooden grip and stock, and the
  sleeve of the player's arm: the mean of red over the mean of blue in three
  fixed rectangles of the picture. Under one light, surfaces of one colour give
  one ratio; wood beside steel does not.
- **Drivers.** MoltenVK 1.4.2 of LunarG's SDK 1.4.363.1; MoltenVK at commit
  `5189f8de` of its main branch, both as `spikes/moltenvk-main-x86_64` builds it
  with Xcode and as `tools/moltenvk-build.sh` builds it with CMake; KosmicKrisp
  built from Mesa for x86-64 (`spikes/kosmickrisp-x86_64`) and the SDK's own, for
  arm64.
- **Hosts.** The native arm64 host of the checkout, and the Rosetta host
  installed on 27 November 2026.
- **Kept the same.** The game keeps a pipeline cache and a settings file per
  graphics device. The owner's copies of both were put back after every boot,
  and for KosmicKrisp, which reports another device id, the settings file was
  given that id so that the game took the owner's settings instead of its own.

## Results

### The picture

| Host | Driver | Change | Grip, red over blue | Sleeve | Picture |
| --- | --- | --- | --- | --- | --- |
| Native | MoltenVK 1.4.2 | none | 1.35 | 1.25 | Grey wood, grey sleeve |
| Native | MoltenVK 1.4.2 | Shader quality high | 1.35 | 1.25 | The same |
| Native | MoltenVK 1.4.2 | `MVK_CONFIG_FULL_IMAGE_VIEW_SWIZZLE=1` | 1.36 | 1.25 | The same |
| Native | MoltenVK 1.4.2 | `MVK_CONFIG_FAST_MATH_ENABLED=0` | 1.37 | 1.28 | The same |
| Rosetta | MoltenVK 1.4.2 | none | 1.37 | 1.28 | The same |
| Rosetta | MoltenVK `5189f8de`, Xcode build | none | 1.70 | 1.05 | Brown wood, blue sleeve |
| Rosetta | MoltenVK `5189f8de`, CMake build | none | 1.62 | 1.08 | Brown wood, blue sleeve |
| Native | MoltenVK `5189f8de`, CMake build | none | not read | not read | In colour, at the team selection |
| Rosetta | KosmicKrisp, x86-64 | The owner's settings | 1.66 | 1.03 | Brown wood, blue sleeve |
| Native | KosmicKrisp, the SDK's | The owner's settings | not read | not read | In colour, at the team selection |

- **With MoltenVK 1.4.2 every surface has the light's colour and no other.**
  Grip, stock, and sleeve give the same ratio, the sunlight's, on both hosts.
  Without lighting (`mat_fullbright 1`) the whole map is neutral grey: palms,
  wooden doors, painted walls, the weapon, the player model, each within six
  parts in a hundred of equal red, green, and blue, and the two hosts' captures
  from one spot agree to the tenth of a level. The sky, the map's distant
  buildings, and the interface keep their colours. (CONFIRMED)
- **With the other drivers the same boots are in colour**: blue paint, green
  palms, brown wood, a blue sleeve, with lighting and without. (CONFIRMED)
- **The two boots at the team selection** did not join a team before the
  capture: with a pipeline cache to build first, the map took longer to load
  than the script waited. The team selection's picture is in colour in both.
- **Nothing in the game's log tells the two apart.** The format properties the
  two MoltenVK builds and KosmicKrisp report for the compressed texture formats
  are the same.

### What the new driver changes besides

- **The pipeline cache is built again.** The game found the cache of 1.4.2
  made for another driver and started a new one, on both hosts.
- **It is not slower.** One boot each on the Rosetta host: the game's own
  report at quit gave 131 frames a second with the CMake build and 128 with
  1.4.2. One pair is not a measurement; eight boots on 28
  November 2026 put the commit 4% ahead, inside the scatter
  ([measurement](MOLTENVK_MAIN_AND_SETTINGS_MEASUREMENT_2026-11-28.md)).
- **At the level of warnings it fills the log**: 257 lines in a boot of about
  ninety seconds, every one saying that Metal cannot disable primitive restart.
  The build the project takes logs errors only.

## Interpretation

- **The defect is MoltenVK 1.4.2's.** Not the host's translation of the game's
  code, which two translators run to the same picture; not the Vulkan bridge,
  which hands the same calls to a driver that draws them right; not a video
  setting. (CONFIRMED)
- **It was there from the first frame.** The captures of 27 November 2026 show
  it too; with nothing to compare, a map of plaster and sand lit by a low sun
  passed for the game's look. (INFERRED, from those captures)
- **Which change in MoltenVK mends it is not known.** 58 commits lie between
  1.4.2 and `5189f8de`. One of them, `cbe49791`, stops a shader converted for
  one arrangement of descriptor sets from serving a pipeline with another,
  which would make a shader read another texture than the game bound; the
  grey picture has the detail of each surface and none of its painted
  pattern, as a material's other textures do. No build between the two was
  tried. (INFERRED)
