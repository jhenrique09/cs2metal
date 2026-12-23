# Decision: a long command buffer reaches Metal as short ones, committed together

## Status

Accepted on 23 December 2026, under the owner's instruction of 22 December to
go on with measurements, tests, and fixes for more frames and for stability.
It adds a patch to the pinned MoltenVK
([build decision](MOLTENVK_BUILD_DECISION.md), point 6) on top of the one that
commits a submission in parts
([decision](COMMAND_BUFFER_PARTS_DECISION.md)).

## Context

- **Apple's driver idles the GPU after eighty render passes in a row that each
  depend on the one before, in one Metal command buffer.** 0.6 to 0.8 ms each
  time. (CONFIRMED,
  [measurement of 22 December](COMMAND_BUFFER_PARTS_MEASUREMENT_2026-12-22.md)
  and `spikes/metal-pass-chain`)
- **The game draws its interface in one command buffer that becomes a long
  run of such passes**: 142 Metal passes in the freeze time, about 200 while
  spectating. The driver committed a submission between command buffers only,
  so that run stayed one Metal command buffer and stalled once or twice a
  frame. (CONFIRMED,
  [measurement](SHORT_COMMAND_BUFFERS_MEASUREMENT_2026-12-23.md))
- **The same passes in Metal command buffers of 32 do not stall**, whether
  each is committed as it is encoded or all are committed together.
  (CONFIRMED, same measurement, in the game and in the probe)
- **Committed as they are encoded, they damage the picture.** A part that is
  on the GPU for half a millisecond or more before the next part of the same
  command buffer reaches Metal comes out with tiles of garbage in up to half
  of such frames; a part the GPU starts on after the next has arrived never
  does. A thread that is held up for a millisecond while it encodes is enough.
  (CONFIRMED, same measurement; the cause inside Apple's driver is UNKNOWN)
- **Metal runs the command buffers of a queue in the order they were
  enqueued, and starts none while one enqueued ahead of it is uncommitted.**
  MoltenVK enqueues each Metal command buffer when it creates it. (Apple's
  documentation of `enqueue`)

## Decision

1. `tools/moltenvk/submit-short-parts.patch` has the encoder end the
   submission's active Metal command buffer where a rendering begins that
   starts a Metal render pass of its own, once that command buffer holds 32
   render passes or more, and go on in the next one.
2. The part that ends is **held**, not committed. When the command buffer is
   encoded, the submission commits its last part first and the held parts
   after it, the first one last. Until that last commit nothing of the command
   buffer can start, so the GPU begins the first part with every other part
   already in Metal.
3. A command buffer that left parts held is committed when it is encoded, as
   the submission commits between command buffers, whatever its last part
   holds.
4. Nothing reaches from one part into the next but what the queue orders: a
   part does not end while an occlusion query is open or its results wait to
   be accumulated, a command buffer with a timestamp query is not split, and
   the temporary buffers of the command buffer are given back when its last
   part is done.
5. A submission holds at most a quarter of the Metal command buffers the queue
   allows at a time, sixteen by default. A held one completes only after the
   last commit, and the queue makes a thread wait for one to complete when all
   are in use.
6. `MVK_CONFIG_SPLIT_AFTER_RENDER_PASSES` in the environment sets the count,
   and `0` never splits a command buffer.
7. No part of a command buffer is committed while the rest of it is being
   encoded. That form is faster by nothing and is the one that damages.

## Consequences

- While spectating in the freeze time the game presents 840 frames in ten
  seconds where it presented 735, 14% more, and in the freeze time as a player
  4% to 7% more. In a round, where the main thread limits the frame, the rate
  is the same.
- A frame is more Metal command buffers on the queue: the interface's command
  buffer is five in the freeze time and about seven while spectating, where
  it was one. MoltenVK allows 64 at a time.
- The GPU gets the interface's command buffer when all of it is encoded, as
  before the patch. Nothing of a frame reaches Metal later than it did.
- The driver is another build, so the conversions of shaders it keeps in
  files are made again in the first run
  ([decision](SHADER_CONVERSION_CACHE_DECISION.md)). The pipeline cache is not
  affected.
- Why a part that runs ahead of the rest of its command buffer comes out
  damaged is not known, and so it is not known that only such parts can. The
  commits the driver makes between command buffers stayed clean under the
  same test, in thousands of frames ([future work](FUTURE_WORK.md)).
