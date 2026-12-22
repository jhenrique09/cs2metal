# A frame's GPU time pass by pass, and indirect counts ahead, 22 December 2026

## Status

Measured in the night of 21 to 22 December 2026 on the owner's Apple M1 Max,
macOS 27.2, on a display of 2560 by 1440 at 165 Hz, with the native arm64 host
built from the checkout at commit `ee8812a` (version 0.1.20) and MoltenVK at
commit `5189f8de` with the patches of `tools/moltenvk/`, at level 5 and then at
level 6. Every boot was offline, with `-insecure`, under the authorization in
`AGENTS.md`; the owner's video settings were put back afterwards. The owner's
other programs were running, one of them at up to 80% of a processor for part
of the night, so frame rates differ between series; boots are compared within a
series, alternating. It follows
[the measurement of 21 December](RENDER_PASS_MERGE_MEASUREMENT_2026-12-21.md).
Not edited after the fact.

## Questions

1. With renderings merged, where does the GPU's time for a frame go?
2. What ends a Metal render pass where the game did not end a rendering?
3. Does converting the indirect buffers of draws with a count before the pass
   begins help, and is the picture the same?
4. What limits the frame after that?

## Method

- **The view.** As on 21 December: `de_dust2`, bombsite A, no bots, a fixed
  place and direction, `+fps_max 0`, a window, every video setting at its
  lowest, 1280 by 720. A second view is the same place with the owner's own
  settings: 1920 by 1080, `msaa_samples` 2, `videocfg_fsr_detail` 2, shadows
  and textures above the lowest.
- **The frame rate and the GPU's utilization.** As on 21 December, over thirty
  seconds.
- **The GPU's time, pass by pass.** A driver built for the test, not in the
  tree, gives every Metal render, compute, and blit pass a counter sample
  buffer: the GPU's timestamp at the start and the end of a render pass's
  vertex stage and of its fragment stage, and at the start and the end of the
  other passes. Three seconds are recorded, about 500 frames. The passes of a
  frame are read in the order they were encoded, and each is charged the time
  by which it moves the end of the frame's GPU work forward. The same driver
  notes, for each render pass, the command that ended it, and how many draws
  and renderings it held.
- **The change.** One driver binary, with `MVK_CONFIG_INDIRECT_COUNTS_AHEAD=0`
  and without it, in alternating boots.
- **The picture.** A capture of the game's window at the end of each boot, a
  boot with nine bots, and Metal's API validation (`MTL_DEBUG_LAYER=1`).
- **The processor.** `sample` over six seconds, for the share of each thread's
  samples that are not blocked; `CS2METAL_TRACE=1` for the system calls of a
  present, in a boot it slows to 14 frames a second.

## Results

### Where the GPU's time goes

At level 5, a frame is 113.4 Metal passes on average and takes the GPU 5.44 ms
from the start of its first stage to the end of its last (median of 487
frames), at 166 frames a second:

| Passes | A frame | GPU time | Each |
| --- | --- | --- | --- |
| Render, one to three draws | 47.2 | 1.95 ms | 41 µs |
| Render, four draws or more | 14.2 | 1.67 ms | 118 µs |
| Render, begun again after an indirect count | 9.0 | 0.62 ms | 68 µs |
| Compute, the game's dispatches | 10.0 | 0.41 ms | 41 µs |
| Compute, converting an indirect buffer by its count | 9.0 | 0.26 ms | 29 µs |
| Blit, copies of buffers and images | 7.0 | 0.25 ms | 36 µs |
| Render, the copy to the swapchain | 1.0 | 0.15 ms | 154 µs |
| Render, no draw, clearing | 13.0 | 0.13 ms | 10 µs |
| Compute, filling buffers | 2.0 | 0.04 ms | 20 µs |
| Render, no draw, loading only | 1.0 | 0.00 ms | |

- **The stages themselves run 3.78 ms of it.** The rest lies between passes.
  (CONFIRMED)
- **A pass with a single small draw moves the frame's end by 22 to 39 µs**, in
  a chain of sixteen such passes, each to a target of its own; its two stages
  run 10 to 20 µs of that. (CONFIRMED, one frame read pass by pass)
- **A pass that only clears costs 10 µs**: no fragment stage is timed for it.
  (CONFIRMED)

### What ends a pass

Per frame, the render passes end at:

| What follows | Passes |
| --- | --- |
| A barrier that is not of other images alone | 39.9 |
| A rendering to other attachments, or one that clears | 26.8 |
| A draw with a count, whose conversion needs a compute pass | 9.0 |
| The end of the command buffer | 5.4 |
| A compute dispatch | 1.0 |

- **Nine times a frame MoltenVK ends a pass the game did not end.** The game
  makes nine `vkCmdDrawIndexedIndirectCount` calls a present, in renderings to
  the full-size colour and depth targets. For each, the driver stores the
  attachments, runs a compute pass that copies the commands the count allows,
  and begins a render pass that loads the attachments again. (CONFIRMED)

### Indirect counts ahead

The patch has `vkCmdBeginRendering` convert the buffers of the draws it can see
coming, in one compute pass before the render pass begins. The same binary,
1280 by 720 at the lowest settings:

| | Without | With |
| --- | --- | --- |
| Metal passes a frame | 113.4 | 96.2 |
| GPU work of a frame, first stage to last, median | 5.44 ms | 4.14 ms |
| GPU time of the frame's command buffers, median | 5.48 ms | 4.19 ms |
| A render pass of one to three draws | 41 µs | 29 µs |

Frames a second and the GPU's utilization, alternating boots:

| View | Without | With |
| --- | --- | --- |
| Lowest settings, first pair | 178.2, 91% | 184.4, 77% |
| Lowest settings, a busier machine | 165.9 and 157.9, 90% | 171.0 and 173.3, 82% |
| The owner's settings | 138.0 and 147.6, 87% and 95% | 154.2 and 158.0, 91% and 92% |
| Lowest, the driver `tools/moltenvk-build.sh` builds at level 6 | 175.0, 90% | 182.7, 78% |

- **A frame takes 24% less GPU time.** (CONFIRMED)
- **Seventeen passes fewer**: the nine render passes begun again, and eight of
  the nine conversions. The passes that remain take less too. (CONFIRMED)
- **3% to 10% more frames at the lowest settings, 7% to 12% at the owner's**,
  where the GPU has more to do. (four pairs and two, on a machine doing other
  work)
- **The picture is the same.** 14,880 of the window's 3.7 million pixels differ
  by more than 8 levels between a boot with the change and one without, and
  19,696 between two boots without it. A frame of a match with nine bots is
  drawn as it should be: the world, which these draws draw, the players, the
  radar, the interface. (CONFIRMED for these views)
- **Metal's validation says nothing** in a boot with the driver built at
  level 6. (CONFIRMED, one boot)

### What limits the frame after that

With the change, at 187 frames a second and 80% GPU utilization:

| Thread | Samples not blocked | In |
| --- | --- | --- |
| Main | 82% | translated code 66%, waking other threads 10% |
| Render | 22% | `vkQueueSubmit` 13%, translated code 6% |
| Each of seven workers | 20% | translated code |

- **The main thread now limits the frame, in translated code.** It is blocked
  18% of the time: 10% in `epoll_wait`, 7% in `futex`. (CONFIRMED, one boot)
- **A present makes about 650 `futex` calls**, half of them wakes, and 19
  times creates an epoll descriptor, adds two descriptors, polls it, and closes
  it. (one boot at 14 frames a second, where calls driven by time count for
  more)

### What did not help

One or two boots each beside boots without the change, 185.8 to 189.5 frames a
second:

| Change | Frames a second |
| --- | --- |
| `CS2METAL_NO_AVX=1` | 149.1 while this session copied a source tree, then 186.4 |
| `FEX_DYNAMICL1CACHE=0 FEX_DISABLEL2CACHE=0` | 187.7, 188.7 |
| x86's `PAUSE` translated to one `isb`, to three, to eight, in a host built for the test | 183.0 and 182.4, 185.1, 182.0, against 186.5 and 183.4 with `yield` |

On this processor `yield` takes 0.4 ns and `isb` 12 ns, so a loop of `PAUSE`
ends some thirty times sooner here than on an x86 processor; the game's frame
rate does not depend on it.

## Interpretation

- With renderings merged, the frame's GPU time is still mostly the fixed cost
  of its passes: 113 of them, of which 70 draw.
- The draws with a count cost seventeen passes, and a store and a load of the
  full-size colour and depth targets each, for a conversion that needs nothing
  the render pass produces. Done first, it costs one compute pass
  ([decision](INDIRECT_COUNT_DECISION.md)).
- After it, on this Mac at the lowest settings, the GPU waits for the
  processor: more frames now need the main thread's translated code to run
  faster, or the processor's memory order
  ([measurement](HARDWARE_TSO_MEASUREMENT_2026-12-02.md)). On a Mac with a
  smaller GPU, and at higher settings, the GPU still limits the frame and the
  whole of the quarter counts.
- What remains for the driver is small: the passes that only clear cost
  0.13 ms a frame together, and five passes a frame end with their command
  buffer ([future work](FUTURE_WORK.md)).

## Open

- The frame rates are from a machine doing other work; a quiet series is the
  owner's to run.
- The reporter's M4 was not measured.
- What the main thread's translated code spends its time on was not looked at.
- The epoll descriptors made and closed nineteen times a frame cost eight host
  system calls each time; what that is worth was not measured.
