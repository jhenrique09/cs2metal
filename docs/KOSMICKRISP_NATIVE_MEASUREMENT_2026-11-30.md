# KosmicKrisp on the native host, 30 November 2026

## Status

Measured on 30 November 2026 on the owner's Apple M1 Max, macOS 27.2, with the
owner's video settings (a full screen window, 1920 by 1080, two-sample
multisampling), at the owner's request after the
[decision](MOLTENVK_BUILD_DECISION.md) to build MoltenVK from a pinned commit:
KosmicKrisp had been measured only under Rosetta 2
([measurement](KOSMICKRISP_X86_64_MEASUREMENT_2026-11-27.md)). Every boot was
offline, with `-insecure`, under the authorization in `AGENTS.md`. The owner
ended the series before its last pair of boots. Not edited after the fact.

## Question

On the native arm64 host, does the Vulkan SDK's KosmicKrisp present as many
frames as MoltenVK?

## Method

- **Drivers.** KosmicKrisp as LunarG's SDK 1.4.363.1 ships it, for arm64 (it
  reports driver version 26.2.99), and MoltenVK at commit `5189f8de` as
  `tools/moltenvk-build.sh` builds it.
- **Boots.** The native host of the checkout, `+map de_dust2` with bots and
  nobody at the keyboard, which leaves the team selection's camera on the
  map, 110 seconds each, alternating, each driver first once to build its
  pipeline cache: MoltenVK, KosmicKrisp, then three pairs planned, of which two
  were run and the third's MoltenVK boot cut short.
- **Read from each boot.** `CS2METAL_VULKAN_TRACE=pacing`, the presents of each
  ten seconds and the intervals between them, and `CS2METAL_THREAD_TRACE=1`,
  the busiest threads of each ten seconds.
- **Kept the same.** Each driver had its own copy of the game's pipeline
  cache, put back before its boots. The settings file was given each driver's
  device id, so that the game took the owner's settings on both. The owner's
  cache and settings were put back at the end.

## Results

| Boot | Presents in each ten seconds, once the map is up | Median interval | End |
| --- | --- | --- | --- |
| MoltenVK, first | 774, 859, 868, 766 | 12.1 to 12.9 ms | Quit when asked |
| MoltenVK, second | 820, 888, 1051, 1095, 1164 | 9.9 to 12.8 ms | Quit when asked |
| MoltenVK, third | 669, 625, 633, 763, 881 | 10.3 to 15.2 ms | Quit when asked |
| MoltenVK, fourth, cut short | 826, 866, 921, 920 | 12.1 to 12.3 ms | Quit when asked |
| KosmicKrisp, first | 675, then 392 with a stop of 13 s | 14.1 to 14.2 ms | Presented nothing more; did not quit |
| KosmicKrisp, second | 552, 348, then 482 with a stop of 11 s | 13.8 to 16.7 ms | Presented nothing more; did not quit |
| KosmicKrisp, third | 667 | 14.6 ms | Presented nothing more; did not quit |

- **Every KosmicKrisp boot stopped presenting within a minute of the map
  coming up**, two of them after stops of 4 to 13 seconds, and presented
  nothing for the rest of its 110 seconds. From then on one thread, the renderer's, was busy
  for 51 to 55% of a processor and the whole process for 0.5 to 0.6 of one;
  the main thread was not among the busy ones. The game did not act on the
  request to quit, and ended at the second signal. (CONFIRMED, three boots of
  three)
- **While it presented, it presented fewer frames**: 55 to 68 a second, at
  median intervals of 13.8 to 16.7 ms, against MoltenVK's 63 to 116 a second at
  9.9 to 15.2 ms. (CONFIRMED for these boots; the spans touch)
- **One KosmicKrisp boot earlier the same evening did not stop**: on
  `de_mirage`, for the [texture colour measurement](TEXTURE_COLOUR_MEASUREMENT_2026-11-30.md),
  the game drew the team selection in colour and quit when asked, about ninety
  seconds after its start.
- **What the renderer's thread ran while nothing was presented was not
  sampled.**

## Interpretation

- **KosmicKrisp is not a driver for the native host today.** On this map it
  stops the game within a minute, and before that it is the slower of the
  two, as it was under Rosetta 2. (CONFIRMED for the stop on `de_dust2`;
  the cause is not known)
- **The question to ask of a later KosmicKrisp is first whether a match
  runs**, then how many frames it presents. A sample of the renderer's thread
  in the stopped state would say whether the driver or the game waits.
