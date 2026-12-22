# The client with its translations kept, and what the compiler's time in a match is, 22 December 2026

## Status

Measured around midday on 22 December 2026 on the owner's Apple M1 Max, eight
performance cores and two efficiency cores, macOS 27.2.1, on a display of 2560
by 1440, with the native arm64 host built from the checkout at commit
`7832071`, FEXCore at commit `1c4f04b7` with the macOS port's patch and the
patches of `native/fex/`, and MoltenVK at commit `5189f8de` with the patches
of `tools/moltenvk/` at level 8, built in a directory of the checkout's
`runs/`. The owner was away from the Mac and allowed boots that take the
screen for forty minutes. Every boot was offline, with `-insecure`, under the
authorization in `AGENTS.md`; the owner's video settings were not changed.
The boots of the dedicated server that close the document were made afterwards
with the owner at the Mac. It follows
[the measurement on the dedicated server](TRANSLATION_CACHE_MEASUREMENT_2026-12-22.md).
Not edited after the fact.

## Questions

1. What does the translation cache do for the client: its way to the map, a
   match, the room on disk?
2. Does FEXCore's validation report a block of the client?
3. The compiler's time grows through a match in which next to nothing is
   compiled. What is it?
4. FEXCore leaves its code buffer for a larger one when it fills. What does
   that cost?

## Method

- **The boot.** The client at the owner's settings in a window of 2560 by
  1440, `+fps_max 0`, `+map de_dust2`; ten seconds after the map is reached
  nine bots are added and the warm-up ended through the engine's remote
  console on the loopback interface, then 120 seconds of the match with the
  player left where the team starts, and the game is told to end. The game
  recorded its pipelines into a copy of the owner's record, with the driver's
  conversions made by a replay beforehand, so that no boot waits for a shader
  another did not.
- **The cache.** `CS2METAL_TRANSLATIONS` naming an empty directory for the
  first boot with it, the same directory afterwards; boots without the
  variable between them.
- **What FEXCore did.** `CS2METAL_FEX_STATS=<file>`, a line every two seconds:
  blocks compiled, the cache's hits, and the time in the compiler's entry, in
  all and on the busiest thread. A window of two seconds in which fewer than
  ten blocks are asked for is called quiet here.
- **The frames.** `CS2METAL_VULKAN_TRACE=pacing`: for each ten seconds the
  median interval between presents, the longest, and how many took more than
  twice the median.
- **The validation.** `FEX_DISKCACHEVALIDATION=1`, on the directory the boots
  before it filled. And the cache's index read afterwards, entry by entry,
  with the sizes in the header of each blob it points to.
- **The second table.** `FEX_DISABLEL2CACHE=0`, which gives each thread
  FEXCore's second table of blocks; FEXCore's default leaves it out.
- **The code buffer.** A host built for the test whose FEXCore starts its
  code buffer at 128 MB, where upstream starts at 16 MB, and one that says
  when it starts a buffer. Neither is in the tree.

## Results

### The way to the map

| Boot | In the map after | Blocks compiled by then | Cache hits | In the compiler's entry, all threads | On the busiest thread |
| --- | --- | --- | --- | --- | --- |
| No cache | 19 s | 119,509 | | 5.32 s | 4.60 s |
| No cache, again | 18 s | 120,371 | | 5.33 s | 4.65 s |
| Cache, the directory empty | 19 s | 45,187 | 64,667 | 4.29 s | 3.76 s |
| Cache | 16 s | 435 | 107,818 | 1.13 s | 0.91 s |
| Cache, again | 15 s | 402 | 113,190 | 1.24 s | 1.01 s |

- **The client reaches its map three seconds sooner**, 15 to 16 s for 18 to
  19, and the busiest thread spends 0.9 to 1.0 s in the compiler's entry
  where it spent 4.6. (CONFIRMED, two boots each way, in turn)
- **A first run finds half its blocks in the cache it is filling.** The
  45,187 blocks it does compile take 4.3 s, nearly what 120,000 take: the
  repeated ones are the small ones. (CONFIRMED) The cache is keyed by the
  code, and the same code stands at many addresses. (INFERRED: a first run of
  the host whose buffer starts at 128 MB, which drops nothing on the way,
  finds as many, 65,992)
- **The files take 332 MB**, 300 MB of translations and 32 MB of index, after
  the first boot and after each one since: 60,928 translations, of 52.6 MB of
  guest code into 166.5 MB of host code. (CONFIRMED)

### The match

| Two minutes of the match | No cache | No cache, again | Cache | Cache, again |
| --- | --- | --- | --- | --- |
| Blocks compiled | 7,209 | 7,502 | 524 | 127 |
| Cache hits | | | 5,765 | 6,789 |
| In the compiler's entry, busiest thread | 2.24 s | 2.40 s | 2.26 s | 2.26 s |
| In a quiet window of 2 s, busiest thread, median | 31 ms | 36 ms | 36 ms | 36 ms |
| In the window the match starts in | 164 ms | 154 ms | 57 ms | 56 ms |
| In a window that asks for 300 to 900 blocks | 47 to 73 ms | 49 to 68 ms | 39 to 45 ms | 39 to 46 ms |
| Presents over twice the median, after the match's start | 17 | 25 | 29 | 52 |
| Longest interval between presents, after the start | 145 ms | 127 ms | 140 ms | 128 ms |

- **The time in the compiler's entry in a match is not compilation.** The
  busiest thread spends 2.2 to 2.4 s of the two minutes there whether it
  compiles 7,500 blocks or 127, and 27 to 46 ms of every quiet window of two
  seconds. (CONFIRMED) The measurement of the morning
  ([long frames of a match](SHADER_CONVERSION_CACHE_MEASUREMENT_2026-12-22.md))
  read that time as "FEXCore compiles 2.0 to 2.5 s of a match on the main
  thread". It does not: what it is follows below.
- **What the cache takes from a match is the bursts.** A window in which 300
  to 900 new blocks arrive costs the busiest thread 13 to 42 ms over a quiet
  one without the cache and 3 to 10 ms with it; the window the match starts
  in, 154 to 164 ms without and 56 to 57 ms with. (CONFIRMED)
- **The pacing of the match shows no gain.** The count of slow presents is
  higher in the two matches with the cache, and one of them holds 34 of its
  52 in ten seconds; the longest intervals are the same. No two matches are
  the same, and four do not separate an effect of this size from the bots'.
  (CONFIRMED that none is shown)

### The validation

- **Three blocks of 135,533 are reported**, each for the size of its host
  code: 2,448 bytes cached and 2,432 compiled, 448 and 3,968, 832 and 10,800.
  No block is reported for its contents. (CONFIRMED)
- **The same three, with the same sizes, in a second validation** of 135,374
  blocks, with another build of the host and a directory filled anew.
  (CONFIRMED)
- **Each is two translations kept under one key.** FEXCore keys a block it
  cannot place in a file by a hash of its first 64 bytes, keeps every run of
  code that begins with them, and loads the first whose bytes are those in
  the guest's memory over the whole of its run, the shorter runs first. Of
  the index's 53,551 keys, 1,699 hold more than one translation and 1,325
  hold runs of different extents. Exactly one key holds a translation of 448
  bytes and one of 3,968: of 65 bytes of guest code and of 5,201. Exactly one
  holds 832 and 10,800: of 230 bytes and of 8,099. And one key holds 150
  translations of 373 to 408 bytes of guest code, 2,416 to 2,464 bytes each,
  among them the two sizes of the third report. (CONFIRMED from the index)
- **So a loaded block may cover a shorter run of code than the compiler would
  take at that address, or the same run cut into blocks otherwise.** It is a
  translation of bytes checked against the guest's memory one by one, and
  where it ends the guest goes on as from any block. (INFERRED from FEXCore's
  lookup; the three blocks were not taken apart)

### What the time in the compiler's entry is

FEXCore gives each thread a table of the blocks it ran, indexed by the low
bits of the guest address, for the jumps whose target is known only when they
run. A target the table does not have enters the compiler, which finds the
block in the table all threads share and puts it in the thread's own, over
whatever had that place. FEXCore counts those entries.

| The dedicated server, ten bots | Default | Default, again | Second table | Second table, again | First table at its full size |
| --- | --- | --- | --- | --- | --- |
| Entries in the first 6 s | 911,616 | 838,467 | 147,452 | 159,353 | 152,518 |
| In the compiler's entry by then | 2.41 s | 2.39 s | 2.02 s | 2.22 s | 2.32 s |
| Entries from 16 to 40 s | 31,327 | 32,888 | 28 | 33 | 21,154 |
| In the compiler's entry in that time | 114 ms | 99 ms | 2 ms | 2 ms | 60 ms |
| The host's memory at 36 s | 1,092 MB | 1,096 MB | 1,276 MB | 1,225 MB | |

Both boots of the client below are of the host whose code buffer starts at
128 MB.

| The client, 98 s of a match, cache full | Default | Second table |
| --- | --- | --- |
| In the compiler's entry, busiest thread | 1.88 s | 0.25 s |
| All threads | 3.21 s | 0.35 s |
| In a quiet window of 2 s, busiest thread, median | 38 ms | 2 ms |
| In a window that asks for 300 to 650 blocks | 39 to 43 ms | 7 to 17 ms |

- **The time is blocks pushing each other out of a thread's table.** With
  the second table, where a block has a place of its own, the server enters
  the compiler 30 times in 24 seconds for 32,000, and the client's busiest
  thread spends 0.25 s of a match there for 1.88. An entry costs about 3 µs.
  (CONFIRMED)
- **The first table at its largest size does not do it**: two thirds of the
  entries stay. (CONFIRMED on the server)
- **The second table takes memory**: 130 to 180 MB on the dedicated server.
  (CONFIRMED) What it takes on the client is **UNKNOWN**, and so is what
  19 ms a second of the busiest thread is worth in frames: the one match with
  it is not a measurement of frame rate.

### The code buffer

- **FEXCore drops every translation when its buffer fills**, and starts one
  of twice the size, from 16 MB up to 128 MB. The dedicated server fills
  16 MB within two seconds of its start and 32 MB within four. (CONFIRMED,
  from the host that says so)
- **Started at 128 MB, little changes**: the server asks for 50,300 blocks
  where it asked for 58,100; the client compiles 114,915 blocks on its way to
  the map for 119,509 and 120,371, in 5.1 s for 5.3; and with the cache full
  the client asks for as many blocks either way, 123,586 for 123,535 and
  123,489 in 130 seconds. (CONFIRMED, one boot of the client each)
  What is dropped early is the code of the start, which does not run again.
- **The client's translations do not fit the largest buffer**: 166.5 MB of
  host code for the distinct ones of a session of two and a half minutes,
  before those that repeat at other addresses. (CONFIRMED from the cache's
  files) So a session drops its translations at least once more whatever the
  first size is, and makes again those it still runs. When that falls in a
  long match, and what the frames around it look like, is **UNKNOWN**: no
  boot here was long enough to show it, and the host that reports a new
  buffer was not run with a window.

## Interpretation

- For the client the cache is three seconds of every start and the edge off
  the bursts of a match; it is not smoothness that a count of slow frames
  shows. It costs 332 MB of disk for each build of the host, the last
  build's being removed.
- The validation's three reports are FEXCore's cache working as it is made,
  not a translation of other code than the guest's.
- The larger find is beside the cache: a fiftieth of the busiest thread's
  time, through the whole of a match, goes to finding blocks that are
  compiled already, and one option of FEXCore removes it for memory.
- FEXCore's largest code buffer is smaller than the client's code. That is a
  candidate for the long frames of a long match that nothing here measured.

## What was not measured

- **A frame rate.** Every boot was a match with bots; a still view at the
  lowest settings, where the processor limits the frame, would show what the
  second table is worth.
- **The client's memory with the second table.**
- **A session long enough to fill the 128 MB buffer**, with the host that
  reports it.
- **The three reported blocks themselves**: their code was not read.
- **A cache not in memory, on the client.** On the dedicated server the host
  reads the files ahead, and the lookups then take what they take with the
  files in memory ([decision](TRANSLATION_CACHE_DECISION.md)).

## What follows

1. The owner decides whether the launcher asks for the cache, on these
   numbers ([future work](FUTURE_WORK.md)).
2. The second table measured on the client: its memory, and a still view
   with and without it.
3. A long match with the host that reports a new code buffer.
