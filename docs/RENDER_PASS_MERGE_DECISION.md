# Decision: a rendering goes on in the Metal render pass of the one before it

## Status

Accepted on 21 December 2026, under the owner's instruction of that day to find
what holds the frame rate back (issue #16), improve it, and commit the remedy.
It adds a patch to the pinned MoltenVK
([build decision](MOLTENVK_BUILD_DECISION.md), point 6).

## Context

- **At the lowest settings the GPU limits the frame, and the resolution does
  not matter.** (CONFIRMED,
  [measurement](RENDER_PASS_MERGE_MEASUREMENT_2026-12-21.md))
- **The game makes about 124 renderings a frame, and MoltenVK a Metal render
  pass for each.** 58 draw the interface into one atlas through small render
  areas, and 26 only clear before the rendering that draws. (CONFIRMED, same
  measurement)
- **Each pass costs an Apple GPU a fixed time.** Without the interface's
  renderings the game presents 41% more frames. (CONFIRMED, same)
- **48 of the 124 follow a rendering with the same attachment views**, load
  them, and have only state and barriers of other images in between.
  (CONFIRMED, same)
- **MoltenVK encodes a command buffer from a list of its commands**, so at the
  end of a rendering it can see what follows.

## Decision

1. `tools/moltenvk/merge-renderings.patch` leaves a Metal render pass open at
   `vkCmdEndRendering` when the next rendering in the command buffer can go on
   in it, and has that rendering go on in it.
2. It can when both are plain renderings (not suspended, resumed, multiview, or
   drawn from secondary command buffers) of the same layers of the same
   attachment views; the second clears and resolves none of them, and the first
   resolves none; and between the two there are only commands that set state
   for later draws (binding, dynamic state, push constants) and barriers made of
   image barriers alone, of images that are no attachment of theirs.
3. The second rendering brings its own render area, to which scissors are held,
   and its own store actions, which the end of the pass uses. The pass is made
   large enough for the render areas of every rendering that will go on in it.
4. A barrier met in between waits, in the open pass, on the fences of the
   encoders before it, and restarts nothing.
5. Anything that ends the open pass before the next rendering begins first gives
   it the store actions the deferred end owed; that rendering then begins a pass
   of its own. A rendering whose attachment mapping was changed is not merged.
6. Only on tile-based deferred renderers. `MVK_CONFIG_MERGE_RENDERINGS=0` in
   the environment turns it off.

## Consequences

- A frame at the measured view takes 17% less GPU time, in 76 Metal render
  passes for 124 renderings, and the one boot at an unlocked screen presented
  26% more frames.
- A barrier of an attachment's own image keeps two renderings apart, as it
  must: the game reads the depth image as a texture in the rendering after
  such a barrier, and a tile-based GPU has not stored it while its pass is
  open.
- A first rendering with a small render area, followed by one that covers the
  target and does not care what it loads, now loads the whole target once where
  it loaded a part before. Not seen in the game's frames.
- With MoltenVK's immediate encoding of commands there is no list to look
  ahead in, and nothing is merged.
- Another program that relies on a pass ending at each `vkCmdEndRendering`
  for something Vulkan does not promise could meet a difference;
  `MVK_CONFIG_MERGE_RENDERINGS=0` is the way back.
- The pipeline cache is not affected: no shader or pipeline changes.
