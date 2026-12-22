# A frame committed to Metal in parts, and an idle GPU after eighty chained passes, 22 December 2026

## Status

Measured in the early morning of 22 December 2026 on the owner's Apple M1 Max,
macOS 27.2, on a display of 2560 by 1440 at 165 Hz, with the native arm64 host
built from the checkout at commit `b8a024e` and MoltenVK at commit `5189f8de`
with the patches of `tools/moltenvk/`, at level 6 and then at level 7. Every
boot was offline, with `-insecure`, under the authorization in `AGENTS.md`; the
owner's video settings were put back afterwards. The frame rates of a series
at the still view repeat within two frames a second. It follows
[the measurement of the passes that remain](PASS_LIMITS_MEASUREMENT_2026-12-22.md).
Not edited after the fact.

## Questions

1. At the owner's settings the GPU limits the frame. Where is its time, pass by
   pass?
2. Why does the GPU sit idle for 0.6 ms before the hundredth pass of every
   frame?
3. Does committing the frame's Metal command buffer in parts remove that, and
   what else does it change?
4. How many render passes should a part hold?
5. Is the picture the same?

## Method

- **The views.** `de_dust2`, bombsite A, no bots, a fixed place and direction,
  `+fps_max 0`, a window. One at the owner's own settings: 1920 by 1080,
  `msaa_samples` 2, `videocfg_fsr_detail` 2, shadows and textures above the
  lowest. One with every video setting at its lowest, 1280 by 720.
- **The frame rate, the frame times, and the GPU's utilization.** As on
  21 December, but over twenty seconds, with no recording running.
- **The GPU's time, pass by pass.** The driver built for the test on
  22 December ([measurement](INDIRECT_COUNT_MEASUREMENT_2026-12-22.md)), which
  gives every Metal pass the GPU's timestamps at the start and the end of its
  stages, and now also notes the time a submit begins and the time of each
  commit. Three seconds are recorded, about 450 frames. Recording slows the
  frame, so frame rates are never taken from a recorded boot.
- **Outside the game.** `spikes/metal-pass-chain`: a run of 200 small render
  passes with the same timestamps, twenty times, in two series.
- **The change.** One driver binary with `MVK_CONFIG_COMMIT_AFTER_RENDER_PASSES`
  at 0 and at other values, in alternating boots: first the test driver, then
  the driver `tools/moltenvk-build.sh` builds at level 7.
- **The picture.** A capture of the game's window at the end of each boot, a
  match with nine bots, and Metal's API validation (`MTL_DEBUG_LAYER=1`).
- **A match.** Nine bots added and the warm-up ended, the player left where
  the round starts, for seventy seconds; the frames of each ten seconds.

## Results

### The frame at the owner's settings

At level 6 the game presents 164 frames a second with the GPU 92% busy. The
submit of a frame is one Metal command buffer of 104 passes, 84 of them render
passes, and takes the GPU 5.94 ms from the start of its first stage to the end
of its last (median of 459 frames).

- **In every frame the GPU is idle for 0.64 ms, 4.9 ms into the frame.** No
  stage of any pass runs in that time. (CONFIRMED, 447 of 457 frames, median
  637 µs; a second recording, 645 µs)
- **It is always before the pass at index 99**, whichever pass that is: in
  some frames a small pass of the interface, in others the one before it or
  after it. (CONFIRMED)
- **79 render passes come before it**, with 13 compute and 7 blit passes among
  them. (CONFIRMED, 448 of 455 frames)
- **The passes after it start one by one**, each 70 to 80 µs after the one
  before ends, where earlier in the frame the vertex stage of a pass runs
  while the fragment stage of the pass before it does. (CONFIRMED)
- **At the lowest settings there is no such gap**: a frame there is 95 passes,
  75 to 77 of them render passes. (CONFIRMED, 521 frames)
- **At level 5 there was one at the lowest settings**: 84 render passes a
  frame, and 0.37 ms idle after the eightieth in 470 of 522 frames and in 435
  of 489. (CONFIRMED, two recordings of the night before read again)

### Outside the game

`spikes/metal-pass-chain` makes the gap with nothing of the game or of
MoltenVK: 200 render passes of one triangle each.

| The passes | Idle between passes |
| --- | --- |
| A target each, or two targets in turn | none over 0.3 ms |
| One target for all | 0.7 to 0.8 ms before pass 80 and before pass 160, every run |
| A target each, one depth texture loaded and stored by all | 0.8 ms before pass 80 and before pass 160 |
| A target each, each sampling the target of the pass before | 0.8 ms before pass 80 and before pass 160 |
| One target, a command buffer committed every 8, 20, or 40 passes | none |
| One target, committed every 60 passes | 0.36 ms before pass 80 in 9 of 20 runs of one series, less in the other |
| One target, committed every 70 or 78 passes | 0.8 ms before pass 80 |

- **Apple's driver idles the GPU after eighty render passes in a row that each
  depend on the one before.** The count begins again after the gap, and goes
  on across command buffers. (CONFIRMED on this GPU; why is not known)
- **Without the timestamps the cost is the same**: 81 passes to one target
  take the GPU 0.7 ms longer than 81 to two targets in turn, and 79 take the
  same. (CONFIRMED)
- **Short command buffers committed as they are encoded do not stall.**
  (CONFIRMED up to 40 passes each)

### Committing the frame in parts

MoltenVK encodes the command buffers of a `vkQueueSubmit` into one Metal
command buffer and commits it at the end of the call. The patch commits what is
encoded after any command buffer of the submission that leaves it with eight
render passes or more. A frame at the owner's settings then goes to Metal in
three parts, of about 22, 21, and 60 passes.

The submit and the GPU, with the test driver recording (medians, 460 and 453
frames):

| | Once | In parts |
| --- | --- | --- |
| The submit, from its start to its last commit | 4.69 ms | 4.83 ms |
| The first commit, after the submit's start | 4.69 ms | 1.12 ms |
| The GPU starts on the frame, after the submit's start | 4.89 ms | 1.43 ms |
| The GPU ends the frame, after the submit's start | 10.90 ms | 7.56 ms |
| GPU time of the frame's command buffers, summed | 5.97 ms | 5.18 ms |
| Frames with a gap over 0.3 ms inside a command buffer | all 460 | 23 of 453 |

Frames a second, the frame times, and the GPU's utilization, with the driver
`tools/moltenvk-build.sh` builds at level 7 and no recording, alternating:

| View | Once (`=0`) | In parts (the default) |
| --- | --- | --- |
| The owner's settings, frames a second | 163.4, 164.7 | 194.8, 194.3 |
| The owner's settings, median frame and 99th percentile | 6.1 ms, 7.3 to 7.4 ms | 4.3 to 4.4 ms, 7.9 to 8.1 ms |
| The owner's settings, the GPU | 93% | 99% |
| The lowest settings, frames a second | 216.4, 217.5 | 220.7, 217.9 |
| The lowest settings, median frame and 99th percentile | 4.1 ms, 7.0 to 7.1 ms | 3.8 to 3.9 ms, 7.5 to 7.6 ms |
| The lowest settings, the GPU | 89% to 90% | 89% to 90% |

- **18% to 19% more frames at the owner's settings.** (CONFIRMED, two pairs,
  and two pairs before them with the test driver: 164.7 and 163.6 against
  194.1 and 193.7)
- **The gap is gone, and the GPU has the frame 3.3 ms sooner** after the
  submit begins: it starts 3.5 ms earlier and takes 0.8 ms less. (CONFIRMED)
- **At the lowest settings the frame rate is the same within its noise**, and
  the median frame is 0.3 ms shorter. (two pairs, and the test driver's
  boots before them: 216.4 and 216.6 once, 211.4 to 221.0 in parts)
- **Frame times spread.** Committing once, every frame at the owner's
  settings took about the GPU's 6.1 ms. In parts, the median frame takes
  4.4 ms and the slowest in a hundred 8 ms, 0.5 to 0.7 ms more than before;
  at the lowest settings 3.8 ms and 7.5 ms, against 4.1 ms and 7.1 ms.
  (CONFIRMED) One frame in three carries a simulation tick of the game on the
  main thread
  ([measurement](EPOLL_POLL_MEASUREMENT_2026-12-22.md)): at 194 frames a
  second, two frames of 4.4 ms and one of 6.8 ms make the 15.6 ms of a tick.
  (an inference from the frame times; the frames were not told apart)
- **The processor works more**: the process uses 4.55 processors where it used
  3.8, the main thread 63% of one where it used 55%, the render thread 60%
  where it used 50%, for the frames it now makes. (CONFIRMED)

### How many render passes a part holds

Frames a second at the owner's settings:

| `MVK_CONFIG_COMMIT_AFTER_RENDER_PASSES` | Test driver | Level 7 |
| --- | --- | --- |
| 0 | 164.7, 163.6 | 163.4, 164.7 |
| 1 | | 187.7, 194.4 |
| 4 | | 192.8, 194.5 |
| 8 | 194.1, 193.7 | 194.8, 194.3 |
| 16 | 190.2, 190.7 | |
| 24 | 189.8, 190.9 | |
| 40 | one part, as 0 | |

- **Eight.** Fewer gains nothing; more commits the first part later. At 40
  the count is never reached before the last command buffer. (CONFIRMED)
- **The parts follow the game's command buffers**: at eight, the last part is
  60 passes, 56 of them render passes, which is the frame's last command
  buffer and what came before it with fewer than eight. (CONFIRMED)

### The picture

- **The same.** At the owner's settings 60,708 and 76,221 of the window's
  3.7 million pixels differ by more than 8 levels between a boot committing in
  parts and one committing once, and 64,638 between two boots committing once;
  at the lowest settings 20,808 and 9,892 against 13,184. (CONFIRMED for these
  views)
- **A match with nine bots is drawn as it should be** at both settings: the
  world, the weapon, the radar, the interface. (CONFIRMED, one capture each,
  with no other player in view)
- **Metal's validation says nothing** in a boot with the driver built at
  level 7. (CONFIRMED, one boot)

### A match with bots

Seventy seconds of a match with nine bots at the owner's settings, the player
standing where the round starts, two boots each way, alternating. Frames in
each period of ten seconds after the first:

| | Frames in ten seconds | Median frame |
| --- | --- | --- |
| Once, first boot | 1244 to 1538 | 5.9 to 7.7 ms |
| In parts, first boot | 1157 to 1373 | 5.1 to 10.5 ms |
| Once, second boot | 1131 to 1267 | 8.2 to 10.3 ms |
| In parts, second boot | 1276 to 1466 | 5.0 to 7.9 ms |

- **The same frame rate, within what two matches differ by.** The first pair
  has 8% fewer frames in parts and the second 12% more. (two pairs) With the
  bots, boots of both kinds make 115 to 155 frames a second, which points at
  the main thread, where an offline match runs them. (an inference; no thread
  was sampled)
- **Frame times are uneven either way**: boots of both kinds have periods
  whose median frame is 10 ms while the frames of the period average 8 ms.
  (CONFIRMED)
- **Each boot has a few frames of 60 to 150 ms** during the match, in boots of
  both kinds. (CONFIRMED; the cause was not looked at here)

### What did not help

- **Encoding ahead of the submit.** MoltenVK can encode each command buffer
  into a Metal command buffer of its own when it is ended, or as it is
  recorded (`MVK_CONFIG_PREFILL_METAL_COMMAND_BUFFERS` 1 and 2): 163.8 and
  164.5, 163.6 and 164.2 frames a second, against 164.7 and 164.2 without.
  (two boots each)

## Interpretation

- At the owner's settings two things held the frame at 6.1 ms. The GPU had
  nothing of a frame until the submit that encodes it ended, 4.7 ms after it
  began with the recorder running; and once it had the frame, the driver idled
  it for 0.64 ms at the eightieth render pass in a row. Committing in parts
  answers both ([decision](COMMAND_BUFFER_PARTS_DECISION.md)).
- The gap was there at the lowest settings too, until level 6. Recordings of
  the night before show it at level 5, where a frame had 84 render passes:
  0.37 ms of idle GPU after the eightieth, in nine frames of ten. Converting
  indirect counts ahead left 75 render passes, and no gap; part of the 24% of
  GPU time [that measurement](INDIRECT_COUNT_MEASUREMENT_2026-12-22.md)
  reported was this gap and not the cost of the passes saved.
- A frame with more render passes than this view has, in one command buffer of
  the game, can still reach eighty in a part: the patch splits between command
  buffers, not inside one ([future work](FUTURE_WORK.md)).
- After the change the GPU limits the two frames in three without a tick, at
  either setting, and the main thread the third.

## Open

- Why the driver idles the GPU at eighty, and whether the number is the same
  on another Apple GPU, is not known. The probe runs anywhere.
- The reporter's M4 was not measured.
- A match against other players was not measured: the bots of an offline
  match load the main thread as a server does, which an online match does not.
