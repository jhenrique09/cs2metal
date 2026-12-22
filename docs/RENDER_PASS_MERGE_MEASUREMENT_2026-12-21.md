# What holds the frame rate at a still view, and merging renderings, 21 December 2026

## Status

Measured on 21 December 2026 on the owner's Apple M1 Max, macOS 27.2, on a
display of 2560 by 1440 at 165 Hz, with the native arm64 host built from the
checkout (version 0.1.17) and MoltenVK at commit `5189f8de` with the patches of
`tools/moltenvk/`, at level 4 and then at level 5. Every boot was offline, with
`-insecure`, under the authorization in `AGENTS.md`; the owner's video settings
were put back afterwards. It answers issue #16, where a player with an M4 Mac
mini reports about 120 frames a second against about 160 under CrossOver at the
lowest settings, and that the resolution changes nothing. Not edited after the
fact.

## Questions

1. Is the frame rate at the lowest settings independent of the resolution here
   too, and what limits it?
2. Where does the time of a frame go?
3. Does letting a rendering go on in the Metal render pass of the one before it
   help, and is the picture the same?

## Method

- **The view.** `de_dust2`, bombsite A, no bots, the warm-up timer stopped, a
  fixed place and direction (`setpos`, `setang`) sent over the game's network
  console; `+fps_max 0`; a window, every video setting at its lowest, no
  anti-aliasing, FSR off. 1280 by 720 unless said otherwise.
- **The frame rate.** Presents in ten seconds from `CS2METAL_VULKAN_TRACE=pacing`,
  over twenty to thirty seconds, after the view has settled.
- **The GPU.** The utilization the GPU's driver reports in the I/O registry,
  every two seconds, and the residency of the GPU's frequency states from
  IOReport.
- **Calls.** `CS2METAL_VULKAN_TRACE=1` for the Vulkan calls of a present. For
  the rest, diagnostics of this session that are not in the tree: the wall time
  of each system call and host call by thread, and the Vulkan commands of one
  frame in order, with the attachments of each rendering.
- **The merge.** One driver binary, with `MVK_CONFIG_MERGE_RENDERINGS=0` and
  without it, in alternating boots.
- **The picture.** The image the game copies to the swapchain, written to a file
  by a driver built for the test, every 1,500th copy; and Metal's API validation
  (`MTL_DEBUG_LAYER=1`).
- **A locked session.** Part of the session ran with the screen locked. macOS
  then hands out drawables 120 times a second and `vkQueueSubmit` waits for
  them, so the presents are 120.0 a second whatever is changed; the GPU's
  utilization at that equal rate is what those boots compare. Boots made while
  the screen was being unlocked are left out.

## Results

### What limits the frame

| Window | Presents a second | GPU utilization |
| --- | --- | --- |
| 1920 by 1080 | 140.2 | 94% |
| 1280 by 720, eight boots | 145.2 to 147.6 | 94% to 95% |
| 640 by 360 | 133.5 | 95% |
| 1280 by 720, `cl_drawhud 0` | 205.8 | 87% |

- **The resolution changes nothing here either.** Nine times fewer pixels, the
  same frame rate. (CONFIRMED)
- **The GPU limits the frame.** The render thread spends 46% of a frame in
  `vkWaitForFences`, 3.1 ms; the main thread waits for the render thread; no
  thread is busy more than 53% of the time; the GPU is at its highest frequency
  all the time. (CONFIRMED)
- **Not what else was tried.** The watch for misaligned locks at 10 ms in place
  of 0.5 ms, `r_low_latency` off: the same frame rate. (CONFIRMED)

### A frame

- 6,787 Vulkan calls a present, 826 of them draws, in 124 renderings
  (`vkCmdBeginRendering`), each a Metal render pass of its own in MoltenVK.
- 58 of the renderings draw the interface's elements into one atlas of 1024 by
  1024, each with a render area of its own of a few dozen pixels, one after
  another in one command buffer.
- 26 renderings draw nothing: they clear, and the rendering that draws follows.
- 49 renderings have the attachment views of the rendering just before them,
  load them all, and have nothing between the two but commands that set state
  and image barriers. In one of those pairs the barrier is of the depth image
  the pair draws to. Two more pairs with the same views have buffer copies and
  compute dispatches between them.
- **The interface's renderings cost 2 ms of a 6.9 ms frame.** Without the
  interface there are 66 renderings, and 41% more frames. (CONFIRMED)

### Merging renderings

With the session locked, 120.0 presents a second in every boot:

| Merging | GPU utilization, one boot each |
| --- | --- |
| off | 85%, 81%, 83%, 82% |
| on | 69%, 69%, 69%, 68%, 70%, 68%, 64% |

With the screen unlocked, the driver built by `tools/moltenvk-build.sh` at
level 5:

| Merging | Presents a second | GPU utilization |
| --- | --- | --- |
| off | 145.9 | 95% |
| on | 184.2 | 92% |
| off | 146.6 | 95% |

- **39% of the renderings go on in the pass before them**: 7,741 to 7,751 of
  each 20,000 at the still view, 8,054 to 8,098 with nine bots playing: 48 of
  the 124, which then make 76 Metal render passes. (CONFIRMED)
- **A frame takes 17% less GPU time**: 6.9 ms to 5.75 ms, from the utilization
  at an equal frame rate. (CONFIRMED)
- **26% more frames at this view**, in one boot with merging between two
  without. (one boot; the GPU time above agrees with it)
- **The picture is the same.** Away from the weapon, which the game deals at
  random, 2,251 pixels of the left 600 columns differ by more than 8 levels
  between a frame with merging and one without, and 2,146 to 3,396 between two
  frames of one boot; the radar, the clock, and the score differ in 13 to 17.
  The team menu, and frames of a minute with nine bots (the players' pictures,
  the kill list, the round's result), are drawn as they should be. (CONFIRMED
  for these views)
- **Metal's validation says nothing** in a boot with merging. Under it, where
  the processor limits the frame, merging presents 94.7 frames a second against
  82.1: the driver also encodes fewer passes. (CONFIRMED, one boot each)
- **The driver's fences between passes cost little once merged.** With the
  waits a render pass makes on the fences of earlier encoders left out, the
  utilization at 120 presents a second is 75% without merging and 66% with it.
  Leaving them out is not safe, and with merging it would gain 3 points. Not
  adopted.

## Interpretation

- At the lowest settings the frame is not filling pixels: it is the fixed cost
  of each render pass on a tile-based GPU, about 124 times a frame. That is why
  the resolution does not matter, on this Mac and, by the same mechanism, on
  the reporter's.
- Direct3D 11 has no render pass boundaries, so a translation of it to Metal
  can keep draws to one target in one pass; Vulkan's dynamic rendering names
  each boundary, and MoltenVK honours each. This would explain CrossOver's
  lead. CrossOver was not measured here.
- The remedy belongs in the driver, which sees a command buffer whole when it
  encodes it: `tools/moltenvk/merge-renderings.patch`
  ([decision](RENDER_PASS_MERGE_DECISION.md)).

## Open

- One boot with merging at an unlocked screen. A second, and a match, are the
  owner's to run.
- The reporter's M4 was not measured. Its GPU is smaller and its frame may be
  limited by something else in part.
- About 13 Metal render passes a frame still only clear, and the scene's command
  buffers each begin a pass on the same attachments
  ([future work](FUTURE_WORK.md)).
- Two renderings of the scene with the same attachments are kept apart by a
  barrier of the depth image, which the second reads as a texture. They cannot
  share a pass on this GPU.
