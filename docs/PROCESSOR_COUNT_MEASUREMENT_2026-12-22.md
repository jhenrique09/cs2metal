# The processor count, the wake count, the compositor, the scene target, and FEXCore's options, 22 December 2026

## Status

Measured in the morning of 22 December 2026 on the owner's Apple M1 Max, eight
performance cores and two efficiency cores, macOS 27.2, on a display of 2560 by
1440 at 165 Hz, with the native arm64 host built from the checkout at commit
`b8a024e`, FEXCore at commit `1c4f04b7` with the macOS port's patch and the
patch of `native/fex/`, and MoltenVK at commit `5189f8de` with the patches of
`tools/moltenvk/` at level 7. Every boot was offline, with `-insecure`, under
the authorization in `AGENTS.md`; the owner's video settings were put back
afterwards. A backup program of the owner's took one core during some of the
boots; where it shows, the table says so. It follows
[the measurement of the frame committed in parts](COMMAND_BUFFER_PARTS_MEASUREMENT_2026-12-22.md),
and asks of five places whether more frames are there. None gave any. Not
edited after the fact.

## Questions

1. The guest is told of the performance cores only, eight on this Mac. Is
   eight the best number, and what does a Mac with four lose?
2. A futex wake for more than one waiter wakes them all. How often does the
   game ask for a few, and does waking exactly that many help?
3. Does the compositor take GPU time from the game?
4. What does it cost to store and load the multisampled scene target between
   the passes that draw to it?
5. Do the options of FEXCore not tried before change the frame rate?

## Method

- **The views.** As before: `de_dust2`, bombsite A, no bots, a fixed place and
  direction, `+fps_max 0`, a window of 2560 by 1440. One with every video
  setting at its lowest, 1280 by 720, where the processor limits the frame;
  one at the owner's own settings, where the GPU does.
- **The frame rate, the frame times, the processor time, and the GPU's
  utilization.** Over twenty seconds, as before.
- **The processor count.** `CS2METAL_CPUS=<n>`, against no setting.
- **The wake count.** A host built for the test, not in the tree, counted the
  futex wakes by the number of waiters asked for, over one boot. A second one
  woke exactly the number asked for where that is 2 to 64, one `__ulock_wake`
  for each, against the host that wakes all.
- **The compositor.** The GPU time each process has accumulated, which the
  GPU's driver publishes in the I/O registry, read twice, ten seconds apart,
  with the game in its match.
- **The scene target.** The recording of 453 frames at the owner's settings
  from the measurement before: the fragment stage of the render passes that
  hold one draw or none.
- **FEXCore's options.** One environment variable a boot, at the lowest
  settings.

## Results

### The processor count

| Processors told | Frames a second, lowest settings | Processor seconds in 20 | 99th percentile of a frame | Frames a second, owner's settings |
| --- | --- | --- | --- | --- |
| 4 | 201.5, 197.0 | 67.2, 66.8 | 7.3 ms, 7.2 ms | |
| 5 | 200.8, 200.9 | 71.5, 70.6 | 7.1 ms, 7.1 ms | |
| 6 | 212.9, 214.0 | 80.2, 80.2 | 7.2 ms, 7.1 ms | 186.8 |
| 8, the default | 221.4, 217.1, 220.8 | 91.3, 90.9, 91.4 | 7.4 ms, 7.7 ms, 7.5 ms | 193.7 |
| 10, all of the Mac's | 212.5, 208.9 | 94.2, 92.9 | 8.0 ms, 8.1 ms | 190.5 |

A fourth boot at eight, with a frame of 30 ms in its window, gave 212.7 and is
left out.

- **Eight is the best of the five.** (CONFIRMED, two boots each at the lowest
  settings; one each at the owner's)
- **Told of all ten, the game makes 4% fewer frames**, and its slow frames are
  slower. (CONFIRMED)
- **Told of four, it makes 9% fewer frames with 26% less processor time.**
  (CONFIRMED for this view) Most of a frame is not work the job threads
  share. (INFERRED)

### The wake count

Futex wakes of one boot, from its start to about a minute into the match:

| Waiters asked for | Wakes |
| --- | --- |
| One | 1,621,730 |
| 2 to 64, 5.1 on average | 86,000 |
| 65 to 1,073,741,823 | 0 |
| All | 1,254,724 |

Of the 1,340,724 wakes for more than one, 274,196 found a waiter.

| | Wakes all | Wakes the number asked for |
| --- | --- | --- |
| Lowest settings, frames a second | 220.8, 199.4 | 218.8, 205.2 |
| Owner's settings, frames a second | 184.7 | 193.4 |

The second pair at the lowest settings ran beside the backup program. The boot
at 184.7 is below the 190.1 to 194.8 the same binary gave in four other boots.

- **Three wakes in a hundred ask for a few waiters.** (CONFIRMED, one boot)
- **Waking exactly that many changes nothing that shows.** (CONFIRMED within
  the spread of the boots)

### The compositor

In ten seconds at the owner's settings the game accumulated 1,057 ms of GPU
time a second by the driver's count, and the compositor none.

- **The compositor does no GPU work while the game's window covers the
  display.** (CONFIRMED for a window of the display's size)

### The scene target

At the owner's settings the scene is drawn to a target of 1286 by 723 with two
samples a pixel, a colour and a depth attachment, in seven or eight passes a
frame, and its depth alone in three more.

| Render passes with one draw or none | Passes | Fragment stage, median |
| --- | --- | --- |
| The scene target, colour and depth | 530 | 27.5 µs |
| The scene target, depth only | 455 | 29.0 µs |
| A target of 64 pixels or fewer across | 5,005 | 5.8 µs |

- **Loading and storing the scene target costs some 22 µs a pass**: at most
  0.24 ms of a frame of 5.1 ms, and only if all eleven passes were one.
  (INFERRED: the one draw of such a pass may itself cover the target)

### FEXCore's options

| Option | Frames a second |
| --- | --- |
| None | 218.7, 213.7 |
| `FEX_X87REDUCEDPRECISION=1` | 196.9, 219.8 |
| `FEX_HALFBARRIERTSOENABLED=0` | 219.1, 216.2 |
| `FEX_MULTIBLOCK=0` | 119.7 |

The boot at 196.9 had a median frame of 5.9 ms, where the other boots of the
series have 3.8 to 4.0; the second boot with the same option did not.

- **Neither of the first two gives frames.** (CONFIRMED within the spread of
  the boots)
- **Blocks compiled one by one cost 45% of the frames.** FEXCore's default,
  several blocks of a function compiled together, is what the game runs with.
  (CONFIRMED, one boot)

FEXCore validates a block's guest bytes at every entry only with
`FEX_SMCCHECKS` at its fullest, or for a block it takes for a Mono runtime's
once its host has told it of one. This host never does, so nothing of the kind
runs in the game's translated code. (CONFIRMED, by reading `Frontend.cpp`,
`Core.cpp`, and `Context.h` of the pinned commit)

## Interpretation

- The default count stands. `docs/ARCHITECTURE.md` had the reason; this is the
  measurement.
- An M1 Max told of four processors keeps 91% of its frames. That is not what
  a Mac with four performance cores does: there the main thread, the render
  thread, the job threads, and Metal's own threads share four cores, and here
  they had eight. What number is best on such a Mac can only be measured on
  one.
- The futex layer's wake-all is not a cost. It stays as it is.
- With the frame committed in parts, the GPU's time at the owner's settings is
  the game's own passes, and nothing else on the Mac takes any of it.

## Open

- On a Mac with four performance cores and six efficiency cores, whether
  `CS2METAL_CPUS=6` or `8` gives more frames than the four the guest is told
  of.
- A window smaller than the display, where the compositor has work.
