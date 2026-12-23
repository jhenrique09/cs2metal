# Decision: a submission is committed to Metal in parts

## Status

Accepted on 22 December 2026, under the owner's instruction of 21 December to
go on looking for frames after [issue #16](RENDER_PASS_MERGE_DECISION.md) and
to be exhaustive. It adds a patch to the pinned MoltenVK
([build decision](MOLTENVK_BUILD_DECISION.md), point 6).

## Context

- **MoltenVK encodes a submission at the submit, into one Metal command
  buffer.** The Vulkan command buffers of a `vkQueueSubmit` are kept as lists
  of commands; the submit encodes them one after another and commits the Metal
  command buffer when the last is done. Until then the GPU has nothing of the
  frame.
- **The game submits a frame as a series of command buffers**, which become
  about a hundred Metal passes, and the submit lasts several milliseconds.
  (CONFIRMED, [measurement](COMMAND_BUFFER_PARTS_MEASUREMENT_2026-12-22.md))
- **Apple's driver idles the GPU after eighty render passes that each depend
  on the one before.** The eighty-first starts 0.6 to 0.8 ms after the
  eightieth ends. A frame at the owner's settings has 84 render passes and the
  gap, before its hundredth pass; a frame at the lowest settings has 75 to 77.
  (CONFIRMED, same measurement, and `spikes/metal-pass-chain` outside the
  game)
- **Short command buffers committed as they are encoded do not stall**, though
  the chain is counted across them. (CONFIRMED, the same probe)
- **MoltenVK already commits in the middle of a submission** when one of its
  command buffers was encoded ahead of the submit: it commits what it has and
  goes on in another Metal command buffer.

## Decision

1. `tools/moltenvk/submit-in-parts.patch` has the submit count the Metal render
   passes it encodes into the Metal command buffer it is filling.
2. After each command buffer of the submission but the last, once that count is
   eight or more, the submit commits the Metal command buffer, and the next
   command buffer begins another.
3. The parts are what a submission with a prefilled command buffer already
   makes: waits for semaphores go into the first, signals and the completion
   of the submission with the last, and Metal runs them in the order they were
   enqueued.
4. No Vulkan command buffer is split.
5. `MVK_CONFIG_COMMIT_AFTER_RENDER_PASSES` in the environment sets the count,
   and `0` commits once, as before.

## Consequences

- At the owner's settings the game presents 194 frames a second where it
  presented 164, and the GPU has a frame 3.3 ms sooner after the submit
  begins. At the lowest settings the frame rate is the same and the median
  frame 0.3 ms shorter.
- Frame times spread: at the owner's settings the median frame takes 4.4 ms
  where every frame took about 6.1 ms, and the slowest in a hundred 8 ms where
  it took 7.3 ms. The frames that carry a simulation tick on the main thread
  are no longer hidden behind the GPU's time for every frame.
- The process uses a fifth more processor time at the owner's settings, for
  the frames it now makes.
- A frame is three Metal command buffers on the queue where it was one, five
  with the copy to the swapchain and the present. MoltenVK allows 64 at a
  time on a queue, and a thread that asks for one more waits for one to end.
- A command buffer of the game that holds eighty render passes of its own
  would still stall: it is not split
  ([future work](FUTURE_WORK.md)). Since 23 December 2026 it is
  ([decision](SHORT_COMMAND_BUFFERS_DECISION.md)).
- The pipeline cache is not affected: no shader or pipeline changes.
