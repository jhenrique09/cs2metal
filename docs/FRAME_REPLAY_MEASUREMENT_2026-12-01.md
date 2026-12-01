# Replaying recorded frames to measure the driver, 1 December 2026

## Status

Measured on 1 December 2026 on the owner's Apple M1 Max, macOS 27.2, with the
native arm64 host and MoltenVK at commit `5189f8de` with the patches of
`tools/moltenvk/`. Every boot was offline, with `-insecure`, under the
authorization in `AGENTS.md`. It asks whether the way Recall
(https://github.com/AsherJN/recall, version 1.6.7) measures its renderer,
recording a match's graphics calls and replaying them off-screen so that two
versions draw the same frames, works for this project with the Vulkan SDK's
GFXReconstruct. Not edited after the fact.

## Questions

1. Does GFXReconstruct's capture layer record a range of frames inside a map
   from the host?
2. Does `gfxrecon-replay` play the capture back, natively on arm64, on the
   same MoltenVK?
3. How much do repeated replays of one capture vary?

## Method

- **Capture.** The SDK's layer (`VK_LAYER_LUNARG_gfxreconstruct`, version
  1.0.5, from `~/VulkanSDK/1.4.363.1/macOS`) loaded through
  `VK_ADD_LAYER_PATH` and `VK_INSTANCE_LAYERS`, frames 7,600 to 7,699
  (`GFXRECON_CAPTURE_FRAMES`), which fall in the still view of the fixed-view
  measurement (`docs/GPU_TIME_MEASUREMENT_2026-12-01.md`).
- **Replay.** `gfxrecon-replay` from the SDK, copied into a bundle of its own
  (`local.cs2metal.gfxreplay`) so that Metal's shader cache is not the one
  programs outside a bundle share, `--swapchain offscreen`, with the pinned
  driver through `VK_DRIVER_FILES`.

## Results

- **With the layer's default memory tracking the game does not start.** The
  layer guards the pages the game maps with page protection and catches the
  faults in its own signal handler; the game's writes come from code the host
  translates, and the fault reached the host as a fault of guest code: a fatal
  fault, status 134. (CONFIRMED, one boot)
- **With `GFXRECON_MEMORY_TRACKING_MODE=unassisted` it records**: 3.8 GB for
  the hundred frames, the game at 60 presents a second meanwhile instead of
  142. (CONFIRMED, one boot)
- **The replay does not play the capture.** The game puts the addresses of its
  buffers (`vkGetBufferDeviceAddress`) into GPU memory. 4,704 buffers got
  other addresses at replay than at capture: MoltenVK reports
  `bufferDeviceAddressCaptureReplay` as unsupported, as Metal chooses a
  buffer's GPU address itself. The replay loaded the captured state, then
  stopped in its first frame, idle, after ten minutes. With `--remove-unsupported`
  only; without it, device creation failed on features the capture names.
  (CONFIRMED)
- So there is no dispersion of replays to report.

## Interpretation

- Replaying recorded frames is out of reach on MoltenVK for this game: the
  addresses the game writes into its buffers cannot be reproduced. It would
  need a driver that can place buffers at chosen GPU addresses.
- The fixed-view measurement of GPU time a frame repeats within 1% between
  boots (three to four boots each time on 1 December 2026), far less than the
  scatter of presents a second between boots, and is what the work of this day
  measured with, in alternating series.
