# Decision: compile new graphics pipelines without holding the frame

## Status

Accepted on 1 December 2026 by the project owner, as the fourth layer of the
plan the [shader cache decision](SHADER_CACHE_DECISION.md) covers the first
three of. The owner chose it over leaving it out and over a faster compile
that would leave every draw in, knowing that it changes what is drawn. It
amends rule 3 of the [anti-cheat and integrity
policy](ANTI_CHEAT_AND_INTEGRITY_POLICY.md) for this one case.

Amended on 22 December 2026 by the owner: the 20 ms the game waits for a
pipeline are counted by the frame, not for each pipeline (item 1 below).

## Context

- **What no record covers still holds a frame.** After the shader cache's
  replay, a first match compiles only the pipelines no earlier session
  reached, but each of those still holds the frame that creates it until Metal
  is done: 700 ms for 24 new pipelines in one measured boot, and seconds in a
  boot with an empty cache ([measurement](SHADER_CACHE_MEASUREMENT_2026-11-30.md)).
  Online, a long enough hold loses the match. (CONFIRMED)
- **The renderer creates a pipeline when it first needs it**, on the thread
  that records the frame. MoltenVK compiles in `vkCreateGraphicsPipelines` and
  returns only when Metal is done. (CONFIRMED from MoltenVK's source at the
  pinned commit)
- **Other translation layers answer this by drawing late.** DXVK's
  asynchronous fork and Steam's own Proton options let a frame go on without a
  pipeline that is still compiling, and leave out what it would have drawn.
  (REPORTED, public documentation of those projects)
- **The game's pipelines are uniform.** All 628 recorded by 1 December 2026
  chain only a `VkPipelineRenderingCreateInfo` and set no flags, no
  specialization constants, and no structures inside the fixed states.
  (CONFIRMED from the local pipeline record)

## Decision

1. **The bridge creates graphics pipelines on workers.** The host's
   `vkCreateGraphicsPipelines` copies each description whole, with everything
   it points to, and hands it to one of four workers, which create it through
   the Vulkan loader without a pipeline cache. While no other pipeline is
   compiling, the game waits up to 20 ms: long enough for any pipeline Metal's
   cache holds (about a millisecond), which the game then gets as before.
   While workers are compiling, it does not wait: a renderer reaching new
   parts of a map creates pipelines by the hundred, and 20 ms for each held
   presents up to 4.6 s apart in the first measurement.
   The millisecond was Metal's part only. Without a pipeline cache MoltenVK
   converted each shader to Metal's language again, 5 ms on average and up to
   64 ms, and 27 to 92 pipelines a session outlasted the wait though Metal
   held their shaders; since 22 December 2026 the driver keeps its
   conversions in files ([decision](SHADER_CONVERSION_CACHE_DECISION.md)).
   Since 22 December 2026 the 20 ms are a frame's, not each pipeline's. The
   game creates several pipelines in a frame, on the thread that records it
   and on three beside it, and the main thread waits for them all: a frame of
   that day's match took 45 ms for five creations of 4 to 20 ms
   ([measurement](SHADER_CONVERSION_CACHE_MEASUREMENT_2026-12-22.md)). The
   waits between one present and the next are added up, and a pipeline
   created once they reach 20 ms gets its stand-in at once. Waits on two
   threads at the same time are counted one after the other, so such a frame
   gives up sooner than it must. With no present for 100 ms, as while a map
   loads, the count starts again. The owner allowed it that day, knowing that
   it leaves more draws out, each for a few frames.
2. **Past the wait, the game gets a stand-in.** The stand-in is a handle of the
   host's own. Binding it binds its pipeline once a worker has made it. While
   that pipeline compiles, nothing is bound and the command buffer's draws
   (`vkCmdDraw`, `vkCmdDrawIndexed`, and their indirect forms) are left out
   until its next bind. Destroying a stand-in destroys its pipeline, now or
   when the worker is done.
3. **Only what can be copied whole is deferred.** A description with flags,
   a base pipeline, or a chained structure other than the rendering formats is
   created as before. So is every compute pipeline: compute work feeds later
   passes, and leaving it out would draw wrong, not late. So, since 15 December
   2026, is every graphics pipeline that draws with neither a depth nor a
   stencil buffer: the game paints textures it keeps with those, a weapon's
   finish among them, once. A finish whose painting was left out stayed black
   ([measurement](SKIN_FLICKER_MEASUREMENT_2026-12-15.md)).
4. **On by default, with a way off.** `CS2METAL_ASYNC_PIPELINES=0` turns it
   off; the app's settings say what it does and offer the same. The Rosetta
   host, whose guest records commands on its own side of the bridge, keeps the
   old way.
5. **The log says what was left out**: the pipelines left to the workers, how
   long each took, and the draws left out meanwhile.
6. **No stand-in reaches the driver.** Besides binds and destroys, the debug
   names and tags a game may give a pipeline are translated, or dropped while
   it compiles.
7. **What a queued pipeline names outlives its worker.** Vulkan lets a game
   destroy a pipeline's shader modules, layout, and render pass once
   `vkCreateGraphicsPipelines` returns, and here it returns before a worker
   has made the pipeline. While a queued pipeline names one of them, the
   game's `vkDestroyShaderModule`, `vkDestroyPipelineLayout`, or
   `vkDestroyRenderPass` waits, and the last worker that names it destroys it.
   Added on 2 December 2026, after a worker crashed in MoltenVK reading a
   pipeline layout the game had destroyed (`MVKPipelineLayout::populateBindOperations`
   on a freed object, in an offline match on an M4 Pro). The log's pipeline
   summary counts the destructions that waited.

## Consequences

- **Measured** on 1 December 2026, offline on de_inferno with both caches
  emptied, the worst case. Without it, the same boot had a game frame of
  1.3 s and presents up to 19 s apart
  ([measurement](SHADER_CACHE_MEASUREMENT_2026-11-30.md)). With it, the
  game's longest frames were 101 to 123 ms in five boots, about 250
  pipelines were left to the workers, which made them in 66 to 75 s, and the
  presents furthest apart after the match started were 1.7, 1.8, and 0.7 s
  apart. Boots with both caches warm, which compile nothing, have the same
  three: 1.7, 1.0, and 0.7 s, at the same moments (as the map's loading ends,
  and as the player joins a team). What is left is not shader compiling.
  Workers at the utility class held the game's own compute pipelines as long
  and took 101 to 105 s, and were left out. One boot sampled by `sample`,
  which suspends the process repeatedly, lost the GPU device to a GPU
  timeout; no boot without it did.
- A first match no longer stops for pipelines Metal must compile. What they
  draw appears a few frames late, the first time only: a weapon, a wall, or a
  player model may be missing for a moment, and a smoke grenade's cloud too.
- That is a change to what is drawn, which rule 3 of the policy forbids where
  it could give an advantage. Here it can do either, and only the first time a
  pipeline is ever used on this Mac; the owner accepts it for online play at
  their own risk, as online play is. The shader cache's record and replay keep
  it rare: with them, a warm session created 291 pipelines without one.
- The pipelines without a depth buffer hold the frame that creates them again,
  the first time each is used on a Mac: with every cache empty,
  56 in the main menu, 43 of them under 0.1 s and the longest 0.7 s. One cold
  match had its longest pause in play at 274 ms, against 139 ms before.
- Pipelines a worker makes are not added to the game's own pipeline cache.
  Metal's cache, which the shader cache's replay fills, holds them instead.
- Four more threads in the host, idle unless a pipeline compiles.
- With the wait counted by the frame, a frame that creates several pipelines
  the Mac has not seen is held 20 ms for them in all, where it was held 20 ms
  for each, and more of them are drawn a few frames late. **Not measured on
  frames**: a session whose caches are full creates no such pipeline, and the
  frame of 45 ms that prompted it was seen once. The unit tests cover the
  count; the client ran a match of five minutes with it, as before.
