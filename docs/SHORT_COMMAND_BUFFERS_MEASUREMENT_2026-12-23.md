# A long command buffer as short Metal command buffers, and frames damaged by the order of their commits, 23 December 2026

## Status

Measured from the evening of 22 December to the morning of 23 December 2026 on
the owner's Apple M1 Max, macOS 27.2, on a display of 2560 by 1440, with the
native arm64 host built from the checkout at commit `45ef999` and one change
not in the tree at the time, the same in every boot (a thread spins 30 µs
before it parks in a wait). MoltenVK at commit `5189f8de` with the patches of
`tools/moltenvk/` at level 8, a test driver built from it with the change and
switches for the tests, and then the driver `tools/moltenvk-build.sh` builds
at level 9. Every boot was offline, with `-insecure`, under the authorization
in `AGENTS.md`, at the owner's video settings: 1920 by 1080, `msaa_samples` 2,
FSR on. The screen was locked from the second hour on, so the picture was read
back from the driver, not captured from the window. It follows
[the measurement of the frame committed in parts](COMMAND_BUFFER_PARTS_MEASUREMENT_2026-12-22.md).
Not edited after the fact.

## Questions

1. How many Metal passes is a frame outside a round, and where are they?
2. Does a long command buffer of the game, encoded into short Metal command
   buffers, run faster?
3. Frames came out damaged when those were committed as they were encoded.
   When, exactly?
4. Is there an order of commits that cannot damage, and does it keep the
   gain?
5. How many render passes should a part hold?

## Method

- **The scenes.** `de_dust2`, nine bots that stand still, `+fps_max 0`, a
  window. *Round*: a living player at a fixed place and direction, the round
  running. *Freeze*: the same player in the freeze time. *Spectator*: a
  spectator in the freeze time, which draws the widest interface.
- **The frame rate.** Presents in a period of ten seconds from the host's
  pacing trace, and the median time between two.
- **The passes.** The test driver lists the Metal passes of a command buffer
  with their attachments and load actions.
- **The picture, by window.** While the screen was on: captures of the game's
  window, a dozen or two a boot, looked at.
- **The picture, by readback.** The test driver copies every drawable it
  presents into a buffer and compares it with the frame before on a grid of
  every fourth pixel, 640 by 360 samples. A frame *differs much* when 600
  samples or more differ by more than 48 levels. The freeze scene is still,
  so a damaged frame differs much from the one before it, and the clean one
  after it differs much from it. Frames are counted from the 3,000th
  presented, past the menu and the loading. A boot of ninety seconds gives
  1,800 to 3,800 frames to count.
- **A late part.** In every second frame, the *gap frames*, the test driver
  pauses for 6 ms at the place under test: after a commit, between two
  commits, or while encoding. *Foreign work* is a small render pass on a
  queue of the test driver's own every 250 µs through the pause.
- **The GPU's times.** Metal's `GPUStartTime`, `GPUEndTime`, and
  `kernelStartTime` of the command buffers on either side of the pause,
  against the uptime clock at the commit and at the end of the pause.
- **The driver's counters.** `SplitSceneCount`, `Allocated PB Size`, and
  `recoveryCount` of the GPU's accelerator in the I/O registry, twice a
  second through a boot.
- **Outside the game.** `spikes/metal-pass-chain`, with a mode that holds the
  command buffers and commits them together, the last first.

## Results

### The passes of a frame

| Scene | Metal passes a frame | Frames in ten seconds, level 8 |
| --- | --- | --- |
| Round | about 113 | 1,125 to 1,130 |
| Freeze | about 200 | 951 to 1,013 |
| Spectator | about 290 | 730 to 755 |

- **Outside a round, half to two thirds of a frame's passes are one command
  buffer**: the last of the frame, 142 Metal passes in the freeze time. Its
  first 31 finish the scene at the render scale and scale it up; the rest
  draw the interface: about 90 small passes into atlases and scratch targets,
  and passes that composite them over the picture. (CONFIRMED, a list of one
  frame's passes)
- **That command buffer is one Metal command buffer at level 8**, which
  commits between command buffers only, and it is longer than eighty render
  passes that each depend on the one before. (CONFIRMED)

### Short Metal command buffers, committed as they are encoded

The encoder commits the submission's Metal command buffer before a rendering
once it holds 32 render passes, and goes on in another.

| Spectator scene, frames in ten seconds | |
| --- | --- |
| Level 8 | 735 |
| Parts of 32, committed as encoded | 830 to 846 |

- **13% more frames while spectating.** (CONFIRMED, alternating boots)
- **The picture was sometimes damaged**: black bands and wedges, tiles of
  stripes, tiles showing another part of the picture, for one frame.
  (CONFIRMED, below)

### When a frame is damaged

By window captures, with the screen on:

| Boot | Captures damaged |
| --- | --- |
| Parts committed as encoded, nothing else | 0 of 45 |
| The same under Metal's validation layer, which slows encoding | 3 of 8 |
| No parts inside a command buffer, validation layer | 0 of 8 |
| A pause after each commit inside: 1 ms | 0 of 15 |
| 3 ms | 3 of 15 |
| 6 ms | 5 of 24 |
| 6 ms, each of the four commits alone | 5, 2, 6, and 8 of 24 |
| The same pause without the commit | 0 of 24 |
| `msaa_samples` 0, pauses of 6 ms | 0 of 24 |
| Commits between command buffers only, a pause of 6 ms after each | 0 of 48 |

By readback, gap frames that differ much, with one commit inside the
interface's command buffer and a pause of 6 ms after it:

| Boot | Gap frames damaged |
| --- | --- |
| No foreign work | 47 of 1,820 |
| Foreign work through the pause, eight boots | 23 of 1,878 to 597 of 1,881 |
| The frame after a damaged gap frame, and every other frame | none damaged |

- **The damaged frame is the frame with the late part**, and only that one.
  (CONFIRMED, every boot)
- **Other work on the GPU raises the rate about fivefold**, and the rate
  differs from boot to boot by more than tenfold with nothing changed.
  (CONFIRMED)
- **The damage is already in the picture when the first part ends.** A copy
  of the full-size multisampled target taken as the last pass of the first
  part shows it in the frames whose final picture has it (453 of 466), and
  not in the others. It lies on the 32-pixel tiles of the render scale, in
  runs of tiles along edges of the scene's geometry. (CONFIRMED, one boot)

What the damage does not depend on, each with a pause of 6 ms:

| Change | Gap frames damaged |
| --- | --- |
| The multisampled source of a resolve stored, not discarded | 95 of 1,772 |
| No texture optimized for the GPU | 131 of 1,724 |
| Depth and stencil cleared at the first pass that loads them after the commit | 596 of 1,785 |
| A pass that is thrown away at the start of the next part, small or full-size | 174 of 1,842; 200 of 1,932 |
| Foreign passes that clear to magenta: no magenta in a damaged frame | 249 of 1,852 |
| MoltenVK's barrier fences synchronized at the commit | 130 of 1,843 |

- **It is no partial render**: `SplitSceneCount` and `recoveryCount` stayed 0
  through a boot with 597 damaged frames, and no Metal command buffer ended
  in an error. (CONFIRMED)
- **Without MoltenVK's fences the whole picture is wrong in every frame**, in
  another way: they are needed, and are not what fails here. (CONFIRMED, one
  boot)

What stayed clean under the same pause and foreign work:

| Boot | Gap frames damaged |
| --- | --- |
| Level 8: a pause after each commit between command buffers | 0 of 492 |
| The same with foreign work | 0 of 852 |
| A pause before the frame's small last submission | 0 of 1,728 |
| Level 8, a foreign pass every 250 µs through the whole boot | 0 of 3,825 |
| Parts committed as encoded, no pause, the same foreign passes | 0 of 4,053 |

### The GPU's times

With one commit inside the interface's command buffer, a pause of 6 ms after
it, and foreign work. *A* is the part committed, *B* the rest of the command
buffer. Medians of 1,284 gap frames of one boot:

| | After A's commit |
| --- | --- |
| The kernel begins to schedule A | 0.1 ms, or about 3 ms when the GPU is behind |
| The GPU starts on A | 2.5 ms; later than the pause's end in two frames of five |
| The pause ends and B is encoded and committed | 6.2 ms |
| The GPU ends A | 5.5 ms after it started |

- **A never ended before B was committed.** The queue did not drain; the
  earlier reading of the pauses, that it must, was wrong. (CONFIRMED, 0 of
  2,617 frames in two boots)

Damage against how long A had been on the GPU when the pause ended:

| A on the GPU | First boot | Second boot |
| --- | --- | --- |
| Not yet: it started after the pause ended | 0 of 235 | 0 of 499 |
| Under 0.5 ms | 0 of 38 | 1 of 58 |
| 0.5 to 1 ms | 0 of 26 | 12 of 46 |
| 1 ms or more | 36 of 1,034 | 338 of 681 |

- **A part the GPU starts on after the next part has arrived is never
  damaged.** (CONFIRMED, 0 of 734)
- **A part that has been on the GPU for a millisecond when the next arrives
  is damaged in up to half of the frames**, and in 3% in a boot where
  something unseen was otherwise. (CONFIRMED)
- **Why the pauses of 1 ms were clean**: at these settings the GPU is 2.5 ms
  behind the encoder, so a part committed 1 ms ahead of the next has not
  started when the next arrives. Where the processor limits the frame the GPU
  is not behind, and a thread held up for a millisecond between two commits
  is enough. (an inference from the times; such a scene was not counted,
  because its picture moves)

### Parts held, and committed together

The encoder ends a part as before, and the submission keeps it uncommitted.
When the command buffer is encoded the submission commits the last part, then
the held ones from the last to the first. Metal starts none of them before
the first, which was enqueued first, is committed.

| Boot, foreign work in every pause | Gap frames damaged |
| --- | --- |
| One held part, a pause of 6 ms while encoding after it | 0 of 1,822 |
| All parts held, a pause of 6 ms after each while encoding | 0 of 478 |
| All parts held, 6 ms between two commits, last to first | 0 of 538 |
| The same, committed first to last | 9 of 515 |

In all 1,271 frames of the first boot that have times, the GPU started on the
first part after the pause had ended.

Three boots in which gap frames took turns, one held part and 6 ms between the
two commits:

| Boot | First to last | Last to first |
| --- | --- | --- |
| 1 | 9 of 916 | 0 of 916 |
| 2 | 78 of 900 | 0 of 899 |
| 3 | 56 of 923 | 0 of 923 |

- **Committed last to first, no frame is damaged, with the same pause that
  damages 143 of 2,739 frames committed first to last.** (CONFIRMED, three
  boots)

### The frame rate with parts held

The test driver, spectator scene, frames in ten seconds, alternating boots:

| | First round | Second round |
| --- | --- | --- |
| No split inside a command buffer | 754 | 739 |
| Parts of 32, held and committed together | 843 | 828 |
| Parts of 32, committed as encoded | 831 | 839 |

Render passes a part, parts held:

| 8 | 16 | 24 | 32 | 48 | 64 | no split |
| --- | --- | --- | --- | --- | --- | --- |
| 825 | 835 | 831 | 830 | 827 | 797 | 739 to 754 |

- **The gain is the short command buffers, not an early start**: held parts
  are as fast as parts committed as they are encoded. (CONFIRMED, two rounds)
- **Any count from 8 to 48.** At 64 a part can pass eighty with the passes
  that were in the Metal command buffer before the command buffer began.
  (CONFIRMED, one boot each)

The probe, 200 passes to one target, twenty runs, two series:

| | GPU time of a run | Idle between passes |
| --- | --- | --- |
| One command buffer | 8.6 and 9.5 ms | 0.6 to 0.7 ms before pass 80 and before pass 160, every run |
| Committed every 20, 32, or 40 passes as encoded | 7.6 to 8.2 ms | none |
| Every 20, 32, or 40, held and committed together, last first | 7.6 to 8.2 ms | none |

- **Outside the game too, short command buffers do not stall when they reach
  Metal together.** (CONFIRMED)

### The driver at level 9

`tools/moltenvk-build.sh` with `submit-short-parts.patch`, frames in ten
seconds and the median frame, alternating boots, two rounds:

| Scene | No split inside a command buffer | Parts of 32, held |
| --- | --- | --- |
| Spectator | 737 and 730; 13.6 and 13.7 ms | 843 and 838; 11.8 and 11.9 ms |
| Freeze | 951 and 1,013; 11.6 and 11.2 ms | 1,019 and 1,050; 11.4 and 11.5 ms |
| Round | 1,130 and 1,125; 11.2 and 11.1 ms | 1,147 and 1,132; 11.0 and 11.3 ms |

- **While spectating, 14% more frames.** (CONFIRMED, two pairs)
- **In the freeze time as a player, 4% to 7% more.** (two pairs; the boots
  without the split differ by 6% between themselves)
- **In a round, the same**: the main thread limits the frame there.
  (CONFIRMED, two pairs)

The last readbacks, of every frame from the 3,000th of a boot, with a part
ended in every frame:

| Boot | Frames read | Damaged |
| --- | --- | --- |
| Freeze, test driver, parts held, a foreign render pass committed every 250 µs | 4,435 | 0 |
| Freeze, test driver, parts held, Metal's validation layer on | 1,778 | 0 |
| Round, test driver, no split inside a command buffer | 5,327 | 0 |
| Round, test driver, parts committed as they are encoded | 4,687 | 0 |
| Round, test driver, parts held | 5,216 | 0 |

- **Held parts stay whole with foreign work between them and under the
  validation layer.** (CONFIRMED) Nine frames of the first boot differ much
  from the frame before them, and none is damaged: they are the two cuts the
  scene makes itself, the respawn that ends the warm-up and the move to the
  scene's position, and the weapon settling after the second. Both fell after
  the 3,000th frame in that boot. Each was looked at as a picture, and the
  pixels that differ after a cut are the weapon's.
- **The round scene does not tell the two orders apart.** (CONFIRMED) Its
  frames differ in 61, 2 and 17 of the three boots, for the same cuts, the
  weapon after them, and once a notice the interface shows for two frames;
  none is damaged, with the parts committed as they are encoded either. The
  freeze time, where the GPU is behind the encoder, is where a part was
  measured running ahead.
- **Metal's validation layer reports nothing.** (CONFIRMED) With it on, the
  test driver with held parts in the freeze time and the driver as
  `tools/moltenvk-build.sh` builds it while spectating (497 frames in ten
  seconds, 20.1 ms a frame under the layer) each wrote the one line that says
  the layer is on, and no other.

## Interpretation

- The interface's command buffer was the last long run of dependent render
  passes in a frame, and the reason a frame outside a round was bound by the
  count of its passes. Short Metal command buffers end that
  ([decision](SHORT_COMMAND_BUFFERS_DECISION.md)).
- Something in Apple's driver goes wrong for a part that is already on the
  GPU when the rest of its command buffer arrives. What is not known: no
  error, no split scene, nothing MoltenVK orders by fences. The damage is at
  the render scale, in the multisampled passes that begin the interface's
  command buffer, and it needs multisampling.
- The commits between command buffers that level 8 makes put parts on the GPU
  ahead of the next one all the time, and stayed clean in every boot here,
  with the same pause and the same foreign work: 0 of 6,897 frames. What
  differs between those boundaries and one inside the interface's command
  buffer is not known either. The passes after a boundary inside it load the
  multisampled depth the scene's passes before it use; the submission after
  the command buffer does not.
- The first form of this change, parts committed as they are encoded, looked
  clean in 45 captures and in 4,053 frames read back, because at these
  settings the GPU is behind the encoder. It was never in a build.

## Open

- The cause inside Apple's driver, and with it a proof that a commit between
  command buffers cannot damage.
- A round was read back with the player standing still. A round with the
  player moving was not: its picture differs from frame to frame, and frames
  are compared with the one before.
- The reporter's M4, and another version of macOS, were not measured.
