# The long frames of a match, and shaders converted again in every run, 22 December 2026

## Status

Measured in the morning of 22 December 2026 on the owner's Apple M1 Max, eight
performance cores and two efficiency cores, macOS 27.2, on a display of 2560 by
1440 at 165 Hz, with the native arm64 host built from the checkout at commits
`b8a024e` to `76fa004`, FEXCore at commit `1c4f04b7` with the macOS port's
patch and the patch of `native/fex/`, and MoltenVK at commit `5189f8de` with
the patches of `tools/moltenvk/` at level 7, and at level 8 for the change.
Every boot was offline, with `-insecure`, under the authorization in
`AGENTS.md`; the owner's video settings were put back afterwards. It follows
[the measurement of five places that hold no more frames](PROCESSOR_COUNT_MEASUREMENT_2026-12-22.md),
and leaves the still view for a match. Not edited after the fact.

## Questions

1. A still view presents 194 frames a second. Where do the long frames of a
   match come from?
2. What does creating a pipeline cost when Metal's cache holds its shaders?
3. Does keeping MoltenVK's conversions in files remove that cost, and what do
   the files take?
4. Does a replay of the record make the conversions the game asks for?

## Method

- **The match.** `de_dust2` at the owner's settings, `+fps_max 0`, a window of
  2560 by 1440; nine bots added and the warm-up ended through the engine's
  remote console on the loopback interface, then two minutes of the match with
  the player left where the team starts. No two matches are the same: the
  bots decide what is on screen, and the player is sooner or later a
  spectator.
- **The long frames.** A host built for the test, not in the tree, wrote every
  present that came 20 ms or more after the one before, and for each thread,
  in windows of a few milliseconds, the time FEXCore spent compiling, the time
  in system calls, in waits, and in calls into the host, with every host call
  of 3 ms or more by name. What is left of a frame on the main thread is the
  game's translated code. A frame is put under what the main thread spent
  most of it on.
- **MoltenVK's own timings.** `CS2METAL_SHADER_TRACE=1`: the count and the
  times of its conversions of SPIR-V to Metal Shading Language and of Metal's
  compilations, from the start of the process.
- **The change.** A driver built with
  `tools/moltenvk/shader-conversion-cache.patch`, with
  `MVK_CONFIG_SHADER_CONVERSION_CACHE_DIR` naming an empty directory for a
  first match and the same directory for the next two.
- **The product's path.** The host of the tree, which records pipelines as the
  launcher has it do and sets the directory itself, against a copy of the
  owner's record: a match with the directory empty, one with the variable set
  to nothing, one on what the first left; then the directory emptied,
  `cs2metal shaders prepare --force` on the copy, and a match on what the
  replay left.

## Results

### The long frames of a match, before

Two matches with the driver at level 7.

| | First match | Second match |
| --- | --- | --- |
| Presents 20 ms or more after the one before | 40, 1,496 ms together | 51, 2,075 ms together |
| Of 20 to 33 ms, 33 to 50, 50 to 100, over 100 | 24, 8, 7, 1 | 30, 9, 9, 3 |
| Main thread mostly in the game's translated code | 26 frames, 814 ms | 36 frames, 1,306 ms |
| Main thread mostly waiting | 11 frames, 512 ms | 13 frames, 658 ms |
| Main thread mostly in FEXCore's compiler | 3 frames, 170 ms | 2 frames, 111 ms |
| Creations of graphics pipelines of 3 ms or more, in the match | 50, 692 ms together, 15 of 19 ms or more | 51, 642 ms, 12 of 19 ms or more |
| Pipelines that outlasted the wait of 20 ms, in the session | 92 | 80 |
| Draws left out for them | 901 | 519 |

- The frames in the game's own code are the game's: a bot joining takes the
  main thread 20 to 27 ms, nine times, and the start of a round about
  140 ms.
- The frames spent waiting are the main thread waiting for the frame to be
  recorded while the render thread, or one of three threads that record
  beside it, waits for a pipeline: up to the 20 ms of the
  [asynchronous pipelines](ASYNC_PIPELINES_DECISION.md), and several in one
  frame make it 40 to 85 ms.
- FEXCore compiles 2.0 to 2.5 s of a match on the main thread, and 3.6 to
  4.6 s on all threads; a burst of it is 15 to 28 ms of a frame.

### What a pipeline costs when Metal has its shaders

MoltenVK's timings over the second match's session:

| | Count | Average | Longest |
| --- | --- | --- | --- |
| SPIR-V converted to Metal Shading Language | 515 | 4.73 ms | 64 ms |
| Metal Shading Language compiled into a library | 627 | 0.13 ms | 2.4 ms |

Metal finds nearly every library in its cache. The conversion before it is
made again in every run: the host creates the game's pipelines without a
`VkPipelineCache`, which is the only place MoltenVK keeps a conversion.

### With the conversions kept in files

Three matches in a row with the test host, the directory empty before the
first.

| | First, directory empty | Second | Third |
| --- | --- | --- | --- |
| Conversions in the session | 411 | 124 | 16 |
| Files in the directory afterwards | 424 | 548 | 565 |
| Creations of 3 ms or more before the match | 110 | 1 | 1 |
| Creations of 3 ms or more in the match | 29, 392 ms | 42, 1,026 ms | 23, 160 ms |
| Of those, 19 ms or more | 10 | 13 | 1 |
| Pipelines that outlasted the wait | 36 | 49 | 1 |
| Draws left out for them | 103 | 494 | 2 |
| Presents of 20 ms or more | 49, 1,559 ms | 49, 2,345 ms | 36, 1,255 ms |
| Main thread mostly waiting | 13 frames, 449 ms | 16 frames, 1,150 ms | 8 frames, 343 ms |

- The second match reached 124 shaders the first had not, and Metal compiled
  one of them for 470 ms: its cache did not hold that one either. Before the
  match the session converted one shader.
- With the files of two matches, the third converted 16 shaders, one pipeline
  outlasted the wait, and two draws were left out.
- The 565 files are 4.5 MB, half of them under 3.4 kB and the largest 61 kB.
  A first form of the files, which held the conversion's configuration whole,
  twice, took 27 MB for 560.

### The product's path

| | Directory empty | Kept nowhere | On the first's files | On a replay's files |
| --- | --- | --- | --- | --- |
| Conversions in the session | 523 | 470 | 15 | 25 |
| Pipelines that outlasted the wait | 37 | 27 | 2 | 6 |
| Draws left out for them | 96 | 73 | 5 | 15 |
| Frames a second at the still view, before the match | 194.6 | 192.7 | 193.7 | 194.3 |

- The replay of the copy of the record, 2,383 pipelines, wrote 1,534 files,
  about 14 MB, in 9 s with Metal's cache full. Of the 539 files the two sessions
  before it had left, 506 were among them under the same names: the replayer
  asks for the same conversions as the game.
- A capture of the window in each match shows the picture whole.

### The replay's driver

The first replay of the test wrote no file. dyld's list of the libraries it
loaded names the Vulkan SDK's `libMoltenVK.dylib`, not the driver in
`VK_DRIVER_FILES`: the replayer was shown the loader's directory as
`DYLD_LIBRARY_PATH`, where dyld looks for every library by its name before it
tries the library's own path, and from a checkout the loader's directory is
the SDK's, which holds a MoltenVK of its own. With the directory given as
dyld's fallback path the list names the driver of the manifest (commit
`76fa004`). The first replay of the copy with the right driver took 157 s,
and the next 9 s.

## Answers

1. From three places: the game's own code on the main thread, which is most
   of them; threads of the game waiting for pipelines; and FEXCore compiling
   code it has not run before.
2. About 5 ms on average and up to 64 ms, all of it MoltenVK converting the
   shaders again, some five hundred times a session.
3. Yes, for every shader the Mac has seen: a session converts 15 to 25
   shaders where it converted about five hundred, 1 to 6 pipelines outlast
   the wait where 27 to 92 did, and 2 to 15 draws are left out where 73 to
   901 were. The long frames of a match go from 40 and 51 to 36 once the
   files are there, and those spent waiting from 11 and 13 to 8. The frame
   rate of a still view is the same. The files take about 5 MB for what
   sessions on one map reach, and 14 MB for a whole record.
4. Yes: 506 of 539.

## What it does not show

- One Mac, one map, and matches that differ from one another by more than the
  change in the count of long frames; the counts of conversions, of pipelines
  that outlast the wait, and of draws left out are the measures that hold.
- What a player sees of a pipeline made late was not looked at, only counted.
- The frames in the game's own code and in FEXCore's compiler are as they
  were ([future work](FUTURE_WORK.md)).
- What the first replay with the right driver compiled for 157 s, and why
  Metal's cache did not hold it, was not looked into.
- A match online was not measured.

## Implications

| Finding | Document | Change |
| --- | --- | --- |
| Every run converts every shader again, and threads of the game wait for it | [Decision](SHADER_CONVERSION_CACHE_DECISION.md) | A patch of the pinned MoltenVK keeps conversions in files, level 8 |
| The replay asks for the same conversions | Same | The replay is given the directory |
| A replay started by `run.sh` loaded the SDK's MoltenVK | [Shader cache decision](SHADER_CACHE_DECISION.md) | Fixed in commit `76fa004` |
| Translated code and its compilation hold the rest | [Future work](FUTURE_WORK.md) | Two rows |
