# Decision: the host can keep FEXCore's translations from one run to the next

## Status

Accepted for the host on 22 December 2026, under the owner's instruction of
that day to do what could be done, without the screen, of what was left of
the long frames of a match; a translation cache was on the list put to the
owner, with what it keeps on disk. The client was measured with it the same
day ([measurement](TRANSLATION_CACHE_CLIENT_MEASUREMENT_2026-12-22.md)), and
with that measurement before them the owner decided, also on 22 December
2026, that **the launcher asks for it**: `run.sh` and the launcher's app set
`CS2METAL_TRANSLATIONS` to `~/cs2-metal/data/translations` unless the
environment already has the variable, and one set to nothing keeps none.

## Context

- **Every run translates the same code again.** FEXCore compiles a block of
  the guest's code the first time a thread reaches it. A boot of the dedicated
  server compiles 58,700 blocks in 2.7 s, 2.4 s of it on one thread, a third
  of its start; a match of the client compiles on the main thread in bursts
  of 15 to 28 ms, inside a frame.
  ([measurement](TRANSLATION_CACHE_MEASUREMENT_2026-12-22.md),
  [the long frames of a match](SHADER_CONVERSION_CACHE_MEASUREMENT_2026-12-22.md))
- **FEXCore has a cache for it**, in the pinned commit: each translation in a
  file, under a hash of the guest code it was made from, loaded by a later run
  in place of compiling. Tried on 28 November it failed in the game, and the
  reason given was that cached code holds addresses of the host
  ([measurement](NATIVE_FIRST_MEASUREMENT_2026-11-28.md)).
- **It held one, and it was this frontend's.** The block that reads the
  time-stamp counter loaded an offset from the address of a zero in the host's
  image. And the cache was told a page of guest code where it needs the
  mapping, so it missed every block that crosses a page. With both mended a
  second boot compiles 7 blocks of 57,900 and is the same instructions, block
  for block, as a boot that compiles them all. (CONFIRMED, same measurement)

## Decision

1. The host turns FEXCore's disk cache on when `CS2METAL_TRANSLATIONS` names
   a directory by an absolute path, and keeps nothing otherwise. An empty or
   relative value keeps nothing, and says so on the standard error.
2. Each build of the host keeps its translations in a directory of its own
   there, named by the UUID the linker gave the executable, and removes the
   directories of other builds when it starts. FEXCore is linked into the
   host, so a build that translates differently is another build; a
   translation is never read by a translator other than the one that made it.
3. Inside it, a directory named by the two things the frontend decides that
   change translated code and that FEXCore does not key its cache by: whether
   the processor keeps x86's memory order
   ([measurement](HARDWARE_TSO_MEASUREMENT_2026-12-02.md)), and the ratio the
   time-stamp counter is scaled by. FEXCore keys the rest: its options and the
   processor's features name the files, and a hash of the guest code the
   block.
4. Two patches of FEXCore go with it. `tsc-without-host-address.patch` keeps
   the host's address out of the block that reads the counter.
   `patchable-immediate-as-loaded.patch` makes a compiled block the same
   instructions as the block the cache would load, so that FEXCore's
   validation (`FEX_DISKCACHEVALIDATION=1`), which reported one block in ten
   for a difference that changes nothing, reports only real ones.
5. The frontend tells FEXCore the whole executable mapping an address is in,
   from the system call layer's table of guest memory, where it told it a
   page.
6. The cache's file is read through a mapping, as FEX's own frontend reads
   it, and a thread of the host reads the build's files through once as the
   game starts. A file the system no longer holds in memory, as after a
   restart of the Mac, otherwise costs the thread that asks for a block a read
   from the disk: with none of the dedicated server's 125 MB in memory its
   lookups took 505 and 523 ms, and with the files read ahead 387 and 395,
   which is what they take when all of it is in memory.
7. `FEX_DISKCACHE=0` in the environment turns the cache off whatever the
   launcher asks, and FEXCore's other options for it stay as they are: the
   file stops growing at 1 GiB.
8. **Nothing kept leaves the Mac.** The files hold translations of the game's
   code and, beside each, the guest code it was made from, which FEXCore
   stores for its validation. Like the record of the game's pipelines and the
   driver's conversions they are never tracked, never put in a release, and
   never sent anywhere.

## What it does not change

- **No guest code or data is changed in memory**, so the
  [transform registry](ARCHITECTURE.md) gains no entry: the translation of a
  block is the translator's own work, as it was, taken from a file instead of
  made again. A block is taken only when the guest's code in memory hashes as
  the code the translation was made from did.
- **Nothing is written inside the game's installation**, and nothing is read
  from it that the game does not map itself.
- **The game runs the instructions it would have run.** That is measured, not
  assumed: 58,453 blocks of a boot, each compiled and compared with its
  cached form, without one difference.

## Consequences

- A second boot of the dedicated server compiles for 0.7 s where the first
  took 2.7, is active 1.3 to 1.5 s sooner, and takes 75 to 80 ms for the tick
  in which ten bots join where it took 167 to 194.
- A first run compiles as before and writes as it goes; it is no slower.
- The client reaches its map in 15 to 16 s where it took 18 to 19, and a
  burst of new blocks in a match costs its busiest thread 3 to 10 ms where it
  cost 13 to 42. The pacing of a match of two minutes shows no gain: most of
  the compiler's time in a match is not compilation.
- The directory takes room: 145 MB for the dedicated server's 58,000 blocks,
  332 MB for a session of the client, and up to 1 GiB and its index.
- A new build of the host starts from an empty directory: the first session
  after an update compiles everything once more.
- Removing the directory, or stopping the game while it writes, costs only
  the translations: FEXCore checks its index entry by entry and each block's
  header and guest hash before it loads one. What it cannot check is a block
  whose bytes were changed on disk, or never reached it before a loss of
  power, under a header that is whole: the game would run what the file holds.
  The directory is the user's own, as the host's executable beside it is, and
  removing it is the remedy.
- What a hit still costs is the lookup, 7.5 µs a block, most of what is left
  of the compiler's time.

## What would change this

- A difference reported by the validation that is not two translations kept
  under one key. The client's validation reports three blocks of 135,533,
  each for its size, and each is that: FEXCore keeps every run of code that
  begins with the same 64 bytes and loads the first whose bytes are the
  guest's, so a loaded block may cover a shorter run than the compiler would
  take there.
- The owner finding that three seconds of a start and shorter bursts are not
  worth 332 MB: a count of slow frames does not show the cache in a match.
- A FEXCore whose cache holds positions instead of patched addresses, which
  the project would take with the next pin.
