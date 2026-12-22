# Decision: an indirect count is converted before the Metal render pass begins

## Status

Accepted on 22 December 2026, under the owner's instruction of 21 December to
go on looking for frames after [issue #16](RENDER_PASS_MERGE_DECISION.md) and
to be exhaustive. It adds a patch to the pinned MoltenVK
([build decision](MOLTENVK_BUILD_DECISION.md), point 6).

## Context

- **Metal has no draw that takes its count from a buffer.** For
  `vkCmdDrawIndirectCount` and `vkCmdDrawIndexedIndirectCount` MoltenVK runs a
  compute pass that copies the commands the count allows into a buffer of its
  own and empties the rest, then draws from that buffer.
- **It runs that pass at the draw**, inside the rendering: it ends the Metal
  render pass, which stores every attachment, and begins another afterwards,
  which loads them again.
- **The game makes nine such draws a frame**, in renderings to the full-size
  colour and depth targets: seventeen of the frame's 113 Metal passes.
  (CONFIRMED, [measurement](INDIRECT_COUNT_MEASUREMENT_2026-12-22.md))
- **Each pass costs an Apple GPU a fixed time**, and a pass begun again costs
  68 µs. (CONFIRMED, same measurement)
- **Nothing inside a rendering writes a buffer.** Vulkan allows no copy,
  fill, or dispatch there, so the indirect buffer and the count hold at
  `vkCmdBeginRendering` what they hold at the draw, unless a shader of an
  earlier draw of the same rendering writes them.
- **MoltenVK encodes a command buffer from a list of its commands**, and
  `vkCmdBeginRendering` already looks ahead in it
  ([merged renderings](RENDER_PASS_MERGE_DECISION.md)).

## Decision

1. `tools/moltenvk/pass-indirect-counts-ahead.patch` has `vkCmdBeginRendering`,
   before it begins a Metal render pass, let every command of the rendering
   encode what it needs done ahead of the pass, and of the renderings that will
   go on in the same pass.
2. A draw with a count converts its indirect buffer there, in a compute pass
   that all such draws share, and the draw later uses the buffer converted for
   it.
3. A draw the look-ahead did not reach converts at the draw as before: one in a
   secondary command buffer, and every one when MoltenVK encodes commands as
   they are recorded.
4. The conversions belong to one beginning of a pass: the next rendering that
   begins a pass of its own starts its own list.
5. `MVK_CONFIG_INDIRECT_COUNTS_AHEAD=0` in the environment turns it off.

## Consequences

- A frame at the measured view is 96 Metal passes where it was 113, and takes
  the GPU 24% less time. At the lowest settings this Mac's processor then
  limits the frame and it presents 3% to 10% more frames; at the owner's
  settings, 7% to 12% more.
- A program whose vertex or fragment shader writes, through a storage buffer,
  the indirect or count buffer of a later draw of the same rendering would have
  that draw see the buffer as it was when the rendering began. The game does
  not; `MVK_CONFIG_INDIRECT_COUNTS_AHEAD=0` is the way back.
- When a pass that was to be shared ends early, the rendering after it converts
  its draws again: a compute pass more, and the same picture.
- The pipeline cache is not affected: no shader or pipeline changes.
