# The processor's memory order on the native host, 2 December 2026

## Status

Measured on 2 December 2026 on an Apple M4 Pro, macOS 27.2, with the native
arm64 host signed for the cross-architecture entitlement by
`tools/host-entitle.sh`, from a development provisioning profile of a paid
developer team. Every game boot was offline, with `-insecure`, under the
authorization in `AGENTS.md`. The Mac was heavily loaded throughout (load
averages from 200 to 700, from other work): the game figures are two pairs of
boots on a busy machine, not a clean series. Not edited after the fact.

## Questions

1. Does `thread_set_x86_64_compat` give a thread x86's memory order, or only
   return success?
2. Does it have to be on for every thread, or is one side enough?
3. Does translated x86 code keep x86's order with it and without FEXCore's
   barriers?
4. What does it gain, in translated code and in the game?

## The switch, in native code

A litmus test, message passing: one thread stores each slot's data, then its
flag; another reads the flag, then the data, and counts the slots whose flag
it saw before their data, which x86 forbids. Two arm64 threads, 65,536 slots a
round on cache lines of their own, the compiler's order kept, three series of
393,216,000 checks for each setting, in a bundle signed with the entitlement:

| Switch on | Out of order, three series |
| --- | --- |
| Neither thread | 3,734, 3,602, 3,755 |
| Both threads | 0, 0, 0 |
| The writer only | 411, 400, 422 |
| The reader only | 35, 38, 56 |

The switch is the processor's memory order, not a no-op: 1.18 billion checks
with it on both threads saw nothing out of order. It is per thread and both
sides need it, so the host turns it on for every thread that runs guest code
and stops the process if one cannot have it (`native/fex/frontend.cpp`).

## Translated code

The `memorder` fixture is the same test in x86-64, built in the Steam Runtime
SDK, run with `cs2metal exec` and 5,000 rounds (327,680,000 checks):

| Host and setting | Out of order |
| --- | --- |
| No memory order (`FEX_TSOENABLED=0`, no entitlement) | 1,246, 1,243 |
| FEXCore's order in software (no entitlement) | 0, 0 |
| FEXCore's order in software (entitled, `CS2METAL_NO_HW_TSO=1`) | 0, 0 |
| The processor's order (entitled) | 0, 0 |

So FEXCore, told that the hardware keeps the order (`SetHardwareTSOSupport`,
as FEX's own frontend does on Linux hosts with hardware TSO), translates
without barriers and the program still sees x86's order. Its run time here
says nothing: the test measures cache lines moving between cores.

A second x86-64 program of memory-heavy work, three runs of each setting, the
same entitled host, medians in milliseconds:

| Work | Software order | The processor's | Gain |
| --- | --- | --- | --- |
| `qsort` of 4 million integers | 485.4 | 464.5 | 4% |
| A particle update, 262,144 particles | 35.1 | 33.4 | 5% |
| `memcpy` and a hash over 64 MiB, four times | 54.6 | 48.7 | 12% |
| Eight threads of particle updates | 20.5 | 20.5 | 0% |
| A pointer chase with writes | 601 | 410 | unread: runs from 243 to 765 ms in both settings, as the scheduler moved the thread between core types |

## The game

One boot on de_dust2 with bots for the Metal shader cache of the new bundle
identifier (after a replay of the shader record), then software and the
processor's order alternately, 120 seconds each, the same entitled bundle.
The last five ten-second periods of each:

| Boot | Memory order | Frames per second | Median frame | 99th percentile |
| --- | --- | --- | --- | --- |
| 1 | software | 102.1 | 9.9 ms | 24.5 ms |
| 2 | the processor's | 115.6 | 8.9 ms | 18.1 ms |
| 3 | software | 86.6 | 12.1 ms | 26.4 ms |
| 4 | the processor's | 102.7 | 9.4 ms | 25.1 ms |

Each boot with the processor's order presented more frames than the boot
before it: 13% and 19% more. The warm-up boot, also with it, ran 100 seconds
and reached the match at 128 to 149 frames per second in its last periods. In
the three boots with the processor's order, about 340 seconds of play, the game
never stopped presenting; on 28 November it stopped within a minute every time
with no memory order at all ([measurement](NATIVE_FIRST_MEASUREMENT_2026-11-28.md)).
No boot crashed.

## What follows

1. The processor's order is what the native host uses wherever it is signed
   for it, and FEXCore's software order everywhere else. `CS2METAL_NO_HW_TSO=1`
   keeps the software order, to compare.
2. A clean alternating series on an idle Mac, of at least four pairs, before a
   figure for the game goes in the README.
3. The same entitlement allows 4 KiB pages for a process the host starts
   ([future work](FUTURE_WORK.md)).
4. Players get it only from a build signed with a profile that allows it:
   `tools/package-app.sh` takes one in `CS2METAL_HOST_PROFILE`.
