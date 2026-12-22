# Translated code kept from one run to the next, 22 December 2026

## Status

Measured on 22 December 2026 on the owner's Apple M1 Max, eight performance
cores and two efficiency cores, macOS 27.2.1, with the native arm64 host built
from the checkout at commits `16ad201` to `72adb25` and the change this
document belongs to, and FEXCore at commit `1c4f04b7` with the macOS port's
patch and the patches of `native/fex/`. Every boot was of the dedicated
server, which opens no window: offline, with `-insecure`, under the
authorization in `AGENTS.md`, its writes in a directory of the checkout's
`runs/`. The owner was using the Mac throughout, so the times are those of a
machine doing other work. **No boot of the client is in this document**: what
the cache does for a match is still to be measured
([future work](FUTURE_WORK.md)). Not edited after the fact.

## Questions

1. Why did FEXCore's disk cache fail in the game on 28 November
   ([measurement](NATIVE_FIRST_MEASUREMENT_2026-11-28.md))?
2. What does a second run still compile, and why?
3. Is a block from the cache the block FEXCore would compile?
4. What does the cache save, and what does it take?

## Method

- **The boot.** `cs2metal run` with `-dedicated -insecure +map de_dust2`,
  kept from sleeping while empty, with ten bots that join without a player.
  The server is active in six seconds; the ten bots join in one tick of the
  simulation, the longest of the boot; each boot is ended after 30 to 50
  seconds, one after 245.
- **What FEXCore compiled.** `CS2METAL_FEX_STATS=<file>`
  ([native host](NATIVE_HOST.md)): the blocks compiled, the time compiling
  took in all and on the busiest thread, and the cache's hits, misses, and
  lookup time, read at 30 seconds. FEXCore counts as compiling everything from
  a miss of its two small tables of blocks on: the search of its third table,
  the cache's lookup, the load of a cached block, the compilation.
- **The cache.** FEXCore's own, of the pinned commit: `FEX_DISKCACHE=1` and
  `FEX_DISKCACHEPATH`, then `CS2METAL_TRANSLATIONS` once the host knew it. An
  empty directory for the first boot of each series.
- **The validation.** `FEX_DISKCACHEVALIDATION=1`: FEXCore loads no cached
  block, compiles each, and reports every one whose cached instructions, with
  the cache's patches applied, differ from the compiled ones.
- **Where the time goes.** `sample` at a millisecond for five and seven
  seconds from the start of a boot. It took a tenth of the samples it should
  have, so its shares are of 213 and 241 samples in the compiler.

## Results

### The boot without a cache

| Boot | Blocks compiled | Compiling, all threads | On the busiest thread | Active after | The tick the bots join in |
| --- | --- | --- | --- | --- | --- |
| First | 58,542 | 3.00 s | 2.57 s | 6.9 s | |
| Second | 58,697 | 2.77 s | 2.40 s | 6.5 s | 176 ms |
| Third | 58,677 | 2.73 s | 2.36 s | 6.4 s | 167 ms |

- **A third of the start is the compiler, on one thread.** (CONFIRMED, three
  boots)
- **After the start the count still grows without a block compiled**: 4 to
  5 ms a second, searches of the third table. (two boots)

### Why the cache failed on 28 November

With the cache as it was, the second boot on the cache of the first:

- **The server measured its ticks at 1,290,157,555,712 ms.** 2,797 of them in
  50 seconds, every one "long". (CONFIRMED, one boot)
- **A block that reads the time-stamp counter held an address of the host.**
  The macOS port adds to the timer an offset loaded from an address the
  frontend gives; cs2metal's gave the address of a zero in its own image,
  which macOS loads elsewhere at every start. The cached block read what lay
  at the old address. (CONFIRMED by the patch below: one change, and the
  second boot times its ticks as the first)
- **That explains the three boots of 28 November**: a fault "at an address
  inside the host's own image" where the old address was not mapped, a stop
  "with every thread idle" where a wait was computed from such a time
  (INFERRED), and no faster start (below).

`native/fex/tsc-without-host-address.patch` reads the timer alone when the
frontend gives no address, and the frontend gives none.

### What a second run still compiled

| Second boot | Hits | Misses | Compiling, all threads | Busiest thread |
| --- | --- | --- | --- | --- |
| The frontend names a page | 52,424 | 5,590 | 2.16 s | 1.82 s |
| The frontend names the mapping | 57,932 | 13 | 0.80 s | 0.62 s |

- **One block in ten missed, and they were the expensive ones.** The cache
  takes a block only if all its guest code lies in the range the frontend
  names for its first byte. The frontend named the page, so every block that
  crosses a page was compiled again in every run, and stored again.
  (CONFIRMED)
- **Named the whole executable mapping, from the system call layer's table,
  13 blocks miss.** 3 to 13 in six boots. (CONFIRMED)

### Whether a cached block is the compiled block

The validation, over the 58,000 blocks of a boot:

| Build | Blocks reported |
| --- | --- |
| As FEXCore is | 6,233 |
| A compiled block loads a 32-bit immediate as the cache does | 197 |
| And an 8-bit one (`native/fex/patchable-immediate-as-loaded.patch`) | 0 of 58,453 |

- **Every report was one kind of difference.** The cache leaves some
  immediates out of the code it compares, and patches them into the block it
  loads, sign-extended from the guest's bytes; a compiled block held the
  decoder's value, cut to the operand size. All 6,233 first differences were
  such a load of a constant (3,658 a `movn` against an `orr`, 2,575 two `nop`
  against a `movz`). The two forms agree in the bits of the operand, and the
  value is used as a register's is, whatever lies above. (CONFIRMED for the
  instructions; INFERRED for the use, from FEXCore's source)
- **With the compiled block made to load what the cache would, no block
  differs.** A block of this boot is the same instructions from the cache as
  from the compiler, and anything the validation reports from now on is a
  real difference. (CONFIRMED, one boot of 58,453 blocks)

### What the cache saves and takes

With the host as this change leaves it, `CS2METAL_TRANSLATIONS` set:

| Boot | Compiled | Hits | Compiling, all threads | Busiest thread | Lookups | Active after | The tick the bots join in |
| --- | --- | --- | --- | --- | --- | --- | --- |
| No cache | 58,677 | | 2.73 s | 2.36 s | | 6.4 s | 167 ms |
| First, the directory empty | 26,611 | 31,529 | 2.46 s | 2.18 s | 0.20 s | 6.7 s | 179 ms |
| Second | 7 | 57,877 | 0.71 s | 0.55 s | 0.43 s | 5.1 s | 75 ms |
| Third, 245 seconds | 5 | 57,897 | 0.74 s | 0.59 s | 0.43 s | 4.9 s | 80 ms |

- **Compiling falls from 2.7 s to 0.7 s, on the busiest thread from 2.4 s to
  0.55 s.** (CONFIRMED, five boots with a filled cache, 0.71 to 0.80 s)
- **The server is active 1.3 to 1.5 s sooner, and the tick in which ten bots
  join takes 75 to 80 ms where it took 167 to 194.** More than half of that
  tick was the compiler. (five boots with a filled cache against five without
  one or filling one)
- **The first run is no slower.** It compiles 26,611 blocks and finds 31,529
  in the cache it is filling: code it had already translated in that run, at
  another address or after its memory changed (which of the two was not
  counted). (CONFIRMED, three boots)
- **What is left is the lookup**, 0.43 s of the 0.71: 7.5 µs a block, to
  decode the block's first 64 bytes, hash them and then the whole block, read
  the cached code, and patch it. In the samples a third of it is hashing, a
  seventh reading the file. Read through a mapping instead of a read for
  each block, the lookups take 0.43 s where they took 0.47. (one boot each)
- **The server ran 245 seconds on the cache**, the bots playing, until it was
  ended: 18 ticks the engine calls long, where a boot of 75 seconds without
  the cache had 19, and no error from FEXCore. (CONFIRMED, one boot)
- **The files take 145 MB** for these 58,000 blocks: 131 MB of translations,
  each with a copy of the guest code it was made from, and 14 MB of index.
  A match of the client translates several times as much; FEXCore stops
  adding at 1 GiB.

## Interpretation

- The cache never was unusable for a reason of its own. It was handed a block
  that held an address of the host, and was told a page where it needed a
  mapping.
- A translation depends on things FEXCore does not key its cache by, because
  the frontend decides them: the build of the host itself, whether the
  processor keeps x86's memory order, and the ratio the time-stamp counter is
  scaled by. The directory is named by all three
  ([decision](TRANSLATION_CACHE_DECISION.md)).
- The dedicated server is the game's simulation without its rendering, sound,
  and interface. The client compiles more, and compiles in the middle of a
  match, where a burst is 15 to 28 ms of a frame
  ([measurement](SHADER_CONVERSION_CACHE_MEASUREMENT_2026-12-22.md)); if the
  ratio measured here holds, such a burst becomes 4 to 8 ms. That is an
  expectation, not a result.

## What was not measured

- **The client**: its start, a map's load, the long frames of a match, the
  size of its cache, and a validation of its blocks. It needs the screen.
- **Hardware memory order**: this host is not signed for it; its translations
  would go to a directory of their own.
- **A cache cut short by a loss of power.** FEXCore checks the index entry by
  entry and a block's header and guest hash before it loads one, and a boot
  killed while it wrote was read by the next without complaint in every
  series here; a block whose bytes never reached the disk was not produced.
- **One boot took 21 s to become active**, the first of a series, started as
  a build of FEXCore ended. Not repeated; the nine after it took 4.9 to 7.1 s.

## What follows

1. The client measured with the cache, and its blocks validated; then the
   launcher asks for the cache, or does not.
2. A key that needs no decoding: FEXCore keys a block of a file it knows by
   the file and the offset, and only code it cannot place by a hash of its
   first bytes. The frontend tells it of no file, so every lookup decodes and
   hashes. Naming the game's modules to it would take most of what is left.
