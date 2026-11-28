# The native host against the Rosetta host, first measurement, 28 November 2026

## Status

A dated record, measured on 28 November 2026 on an M1 Max with macOS 27.2.1,
after the [first native boots](NATIVE_FIRST_BOOTS_2026-11-28.md). One series of
alternating boots, nobody at the keyboard: enough to see the size of the gap,
not to rank small changes. Not edited after the fact.

## Method

`+map de_dust2`, offline, 150 seconds a boot, the owner's video settings
(1920 by 1080, CMAA2), `CS2METAL_VULKAN_TRACE=pacing` and
`CS2METAL_THREAD_TRACE=1`. The Rosetta host is the installed one, of `main`; the
native host is the `native` branch's release build, with FEXCore's defaults:
x86 memory order kept in software for scalar accesses, not for vector accesses
or memory copies. Order: native (to warm caches, not counted), Rosetta, native,
Rosetta, native. Whether frames reach the screen was not checked by eye: a
screen capture of either host's full-screen window comes out black.

## Presents

Presents in each ten-second period, in the order the host reported them:

| Boot | Presents per period |
| --- | --- |
| Rosetta 1 | 3, 825, 962, 932, 867, 959, 960, 956, 973, 975, 869, 880, 682, 689 |
| Native 1 | 1, 173, 58, 936, 639, 747, 851, 648, 572, 834 |
| Rosetta 2 | 3, 827, 962, 940, 879, 967, 968, 991, 996, 999, 999, 982, 988, 987 |
| Native 2 | 1, 181, 57, 932, 637, 686, 727, 658, 653, 614 |

- In the match, the native host presents 610 to 850 times a period where the
  Rosetta host presents 870 to 1000: about 70% of its frame rate.
- The native host reports four periods fewer in the same 150 seconds: it
  reaches the match about 40 seconds later. Translating the game's code again
  at every start is the likely cost; it was not taken apart.
- At the main menu both hosts present 600 times a period, the display's rate
  ([first boots](NATIVE_FIRST_BOOTS_2026-11-28.md), boot 12).

## Threads

The busiest threads over ten seconds of the match, of one processor:

| Thread | Rosetta 2 | Native 2 |
| --- | --- | --- |
| The game's main thread | 55 to 56% | 55 to 69% |
| The busiest render thread | 61% | 23 to 29% |
| Each of the seven job threads | 19% | 19 to 23% |
| All threads | 3.0 processors | 2.6 to 3.0 processors |

The render thread, which runs MoltenVK, takes half of what it takes translated,
although each Vulkan command now crosses to the host one by one (commands are
not recorded on the guest's side on this host). The main thread, which runs the
game's own code, takes more, and is the busiest thread: it is what limits the
frame.

## Memory order off

Two more native boots with `FEX_TSOENABLED=0`, x86 memory order not kept at
all: 840 to 950 presents in the periods they ran, near the Rosetta host's, and
both stopped presenting within a minute, the process idle, and had to be ended
by a second SIGTERM. So the software memory order costs about a quarter of the
frame rate, and the game does not run without it.

## The alignment watch, made fast

A boot into the match rewrites about seven thousand misaligned ordered accesses
(7,104 in 110 seconds, by the host's own count), each after the
[alignment watch](NATIVE_HOST.md) notices its thread stuck. In the series above
the watch looked every 4 ms and wanted two samples, so each access cost its
thread 8 to 12 ms: about a minute of stopped threads in all, most of it while
the map loaded. The watch now looks every half millisecond, only at threads in
translated code, and acts on the first sample when the fault's address is the
one the instruction accesses. One boot after that change, same method:

| Boot | Presents per period |
| --- | --- |
| Native, fast watch | 1, 518, 1001, 879, 840, 832, 837, 821, 875, 891 |

It reaches the match in the second period, as the Rosetta host does, and
presents 820 to 890 times a period in it: about 88% of the Rosetta host's
frame rate, from one boot. The main thread is at 65% of a processor.

## FEXCore's disk cache, tried

FEXCore's per-block disk cache (`FEX_DISKCACHE=1`) runs the fixtures, and
halves the second run of one. In the game, of three boots one stopped early
with every thread idle, one ran with no faster start, and one ended on a fault
at an address inside the host's own image: cached code holds host addresses,
which macOS places anew at every start. Not usable as it is. The start it was
meant to shorten turned out to be the alignment watch's, above.

## What follows

1. Memory order kept only where it is needed, since all of it is too much and
   none is not enough.
2. Commands recorded on the guest's side again, to give the main and render
   threads back the crossings.
3. A translation cache on disk, once its code holds no host address; what it
   would gain is now unmeasured, since the slow start had another cause.
