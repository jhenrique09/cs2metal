# The Metal passes that remain, and two ways to save more of them, 22 December 2026

## Status

Measured on 22 December 2026 on the owner's Apple M1 Max, macOS 27.2, on a
display of 2560 by 1440 at 165 Hz, with the native arm64 host built from the
checkout at commit `6c43515` and MoltenVK at commit `5189f8de` with the patches
of `tools/moltenvk/` at level 6, and two changes to it built for the test, not
in the tree. Every boot was offline, with `-insecure`, under the authorization
in `AGENTS.md`; the owner's video settings were put back afterwards. Boots are
compared in alternating pairs. It follows
[the measurement of the night before](INDIRECT_COUNT_MEASUREMENT_2026-12-22.md),
which left two ideas in the future work: folding the passes that only clear
into the pass that draws, and carrying a pass from one command buffer of a
submission to the next. Not edited after the fact.

## Questions

1. What is a clear folded into the pass that loads its target worth?
2. What is a Metal render pass carried across command buffers worth?
3. What ends the passes that remain?

## Method

- **The view.** As before: `de_dust2`, bombsite A, no bots, a fixed place and
  direction, `+fps_max 0`, a window, every video setting at its lowest, 1280 by
  720.
- **The GPU's time.** The driver built for the tests of the night before, with
  the GPU's timestamps on every Metal pass, three seconds a boot; the frame
  rate from boots without the recording.
- **Held clears.** A rendering that holds no draw makes no Metal pass. Its
  clear is kept and becomes the load action of the next pass that loads the
  same attachment; a barrier of the image, another use of it, or the end of the
  command buffer encodes it as a pass after all. One binary, with the change
  and without, by an environment variable.
- **Across command buffers.** The submission encodes a command buffer together
  with the next one when the last rendering of the first can go on, by the
  rules of [the merge](RENDER_PASS_MERGE_DECISION.md), as the first rendering
  of the second. The same binary counts, for every pair of command buffers,
  why it could not.
- **The picture.** A capture of the game's window at the end of each boot; the
  count of pixels that differ by more than 8 levels.

## Results

### Held clears

| | Without | With |
| --- | --- | --- |
| Metal passes in the frame's large command buffer | 93.9, 93.8 | 85.4, 85.1 |
| GPU work of a frame, median | 4.07 ms, 4.03 ms | 4.00 ms, 3.99 ms |
| Frames a second | 210.9, 211.5 | 210.9, 211.2 |
| Pixels that differ from the other boot of the pair | 14,288 between the two without | 9,152 and 21,104 |

- **Nine passes fewer, and 0.05 ms of the GPU's 4: 1.3%.** The frame rate does
  not move. (CONFIRMED, two pairs)
- **The picture is the same.** (CONFIRMED for this view)
- **An earlier test had promised 20%, and was wrong.** A driver that skipped
  the passes without doing their clears took 3.24 ms a frame instead of 4.05.
  At a still view the depth of the frame before then stands in for the clear,
  and the draws that follow fail their depth test: the saving was the shading
  not done, not the passes. (CONFIRMED)

### Across command buffers

| | Without | With |
| --- | --- | --- |
| Metal passes in the frame's large command buffer | 94.2, 94.1 | 93.3, 93.7 |
| GPU work of a frame, median | 4.03 ms, 4.04 ms | 4.07 ms, 4.02 ms |
| Frames a second, recording | 212.7, 212.2 | 211.9, 199.9 |
| Frames a second, not recording | 211.0, 196.4 | 212.7, 212.1 |
| Pixels that differ from the other boot of the pair | 24,400 between the two without | 25,744 and 23,192 |

- **Six passes in ten frames, and nothing the GPU's timestamps show.**
  (CONFIRMED, two pairs)

Of the command buffers that end in a rendering and are followed by another in
the same submission, in a match:

| What the next command buffer begins with | Share |
| --- | --- |
| A barrier of an attachment of that rendering | 63% |
| A rendering that can go on in the pass | 16% |
| No rendering at all | 11% |
| A rendering to other attachments | 4% |
| The first one ends with barriers of buffers, or a dispatch | 5% |

- **The barriers are real.** They move the depth target between the layout in
  which it is drawn to and the ones in which shaders sample it, or the colour
  target to the one in which it is sampled: what follows reads the texture, so
  the pass must have stored it. (CONFIRMED, by the layouts and access masks
  of the barriers)

### What ends the passes that remain

The frame's large command buffer holds 95.4 passes, over 500 frames:

| Passes | A frame |
| --- | --- |
| Render, ended by a barrier of an attachment, with a rendering to other attachments after it | 31.9 |
| Render, followed at once by a rendering to other attachments | 19.0 |
| Render, no draw, clearing | 14.0 |
| Compute, the game's dispatches and the conversion of indirect counts | 13.0 |
| Blit, copies of buffers and images | 7.0 |
| Render, ended with their command buffer | 5.4 |
| Render, ended by a copy, a fill, or a dispatch | 4.9 |
| Render, ended by a barrier of an attachment, with a rendering to the same attachments after it | 0.3 |

- **Fifty-one render passes a frame are followed by a rendering to other
  attachments**: the chains that halve and double a picture, the layers of the
  interface, each drawn to a target of its own that the next one samples.
  (CONFIRMED)
- **Five of the thirteen compute passes follow another compute pass**; a
  barrier between two dispatches gives the second an encoder of its own.
  (CONFIRMED)

## Interpretation

- With renderings merged and indirect counts converted ahead, the passes that
  remain are the game's own order: a target is drawn, then sampled. No rule of
  the driver's ends a render pass the game did not need ended, save the
  clears, and those are cheap.
- A pass that only clears costs the GPU 6 µs. Folding nine of them takes some
  250 lines of the driver that must be right about every later use of the
  image, for 1.3% of the GPU's time. Not adopted.
- A pass carried across command buffers saves less than one a frame. Not
  adopted.
- More frames at this view are no longer the driver's to give. The GPU's time
  is the game's passes, and the processor's is the game's translated code
  ([measurement](EPOLL_POLL_MEASUREMENT_2026-12-22.md)).

## Open

- The five compute encoders a frame that follow another could be one with it,
  since one serial encoder keeps their order: some 0.06 ms a frame by the cost
  of the passes around them. Not tried.
- A view with more on screen, and the owner's settings, were not measured for
  these two changes.
