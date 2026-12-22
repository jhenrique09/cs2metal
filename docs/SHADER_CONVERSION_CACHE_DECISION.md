# Decision: the driver keeps its conversions of shaders in files

## Status

Accepted on 22 December 2026, under the owner's instruction of 21 December to
go on looking for frames after [issue #16](RENDER_PASS_MERGE_DECISION.md) and
to be exhaustive. It adds a patch to the pinned MoltenVK
([build decision](MOLTENVK_BUILD_DECISION.md), point 6) and one more kind of
file beside the record of the game's pipelines
([shader cache decision](SHADER_CACHE_DECISION.md)).

## Context

- **MoltenVK makes a pipeline's shaders in two steps.** It converts the
  SPIR-V to Metal Shading Language with SPIRV-Cross, then has Metal compile
  the result. Metal keeps what it compiles from run to run, for each bundle;
  MoltenVK keeps its conversions only in a `VkPipelineCache`.
- **The game's pipelines are created without one.** The host creates them on
  workers of its own, several at a time, and MoltenVK's cache holds one lock
  across the conversion and the compilation
  ([asynchronous pipelines](ASYNC_PIPELINES_DECISION.md), point 1). Loaded
  from its data, that cache also compiles everything it holds before the
  first pipeline is made.
- **So every run converts every shader again.** About 550 conversions in a
  session with one match, 4.4 to 5 ms each on average and up to 64 ms, while
  Metal's part, found in its cache, takes a tenth of a millisecond.
  (CONFIRMED, [measurement](SHADER_CONVERSION_CACHE_MEASUREMENT_2026-12-22.md))
- **A thread of the game waits for each.** The asynchronous pipelines have the
  game wait up to 20 ms for a pipeline, "long enough for any pipeline Metal's
  cache holds"; with the conversion that is not so. In a match of two minutes
  with nine bots, 50 creations took 3 ms or more and 15 of them the whole
  wait, and a pipeline that outlasts the wait has its draws left out until it
  is made. (CONFIRMED, same measurement)

## Decision

1. `tools/moltenvk/shader-conversion-cache.patch` has MoltenVK write each
   conversion to a file, and read the file where it would convert the same
   SPIR-V with the same configuration again, in this run or a later one.
2. A file is named by the hash and size of the SPIR-V, as MoltenVK itself
   tells shaders apart, and by the SHA-256 digest of the conversion's
   configuration. It holds that digest, what the conversion leaves in the
   configuration (which inputs, outputs and resources the shader uses), the
   conversion's result, and the Metal Shading Language, compressed. It is read
   only when it is whole and its digest is the configuration's; anything else
   is converted, as before.
3. A file is written under a name of the writing thread's own and renamed, so
   that the game's workers, and a replay beside them, find a whole file or
   none.
4. Each build of the driver keeps its own files, in a directory named by the
   UUID the linker gave the library, and removes those of other builds when it
   first keeps one: a conversion is the work of the converter that build
   holds.
5. The driver keeps nothing unless `MVK_CONFIG_SHADER_CONVERSION_CACHE_DIR`
   names a directory by an absolute path. The host sets it for the game to
   `conversions` in the directory of the record, `CS2METAL_PIPELINE_CACHE`:
   `~/cs2-metal/data/pipelines/conversions`. A value already in the
   environment stands, and an empty one keeps no conversions.
6. The replay of the record is given the same directory. After a change of
   driver the record is replayed for Metal's cache anyway ("Preparing
   shaders"), and the new driver's conversions are made there, before a match
   needs them.
7. **Nothing kept leaves the Mac.** The files hold the game's shaders, in
   another language. Like the record they are never tracked, never put in a
   release, and never sent anywhere.

## Consequences

- From the second session on, a pipeline whose shaders the Mac has seen is
  made in about a millisecond, as the asynchronous pipelines took for
  granted, and its draws are not left out.
- A first session converts as before and writes about five hundred files; a
  match reaches shaders the ones before it did not, and those are converted
  once.
- The directory takes room: about 5 MB after three matches on one map, 14 MB
  for a record of 2,383 pipelines replayed whole.
- Removing the directory, or any file in it, costs only the conversions. A
  game killed while it writes a file leaves one with a temporary name, which
  nothing reads.
- A file that does not read as one is converted again and written over. A
  file that reads whole but was changed on disk would give the driver another
  shader than the game's: the directory is the user's own, as the record and
  Metal's cache are.
- Nothing of the guest is changed or read for it: the driver keeps its own
  work on what the game hands it.
- What a match still waits for is what no file holds: shaders seen for the
  first time, which the 20 ms wait and the workers still cover, and the
  translated code of the game itself ([future work](FUTURE_WORK.md)).
