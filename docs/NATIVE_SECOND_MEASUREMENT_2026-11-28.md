# The native host against the Rosetta host, second measurement, 28 November 2026

## Status

A dated record, measured on 28 November 2026 on an M1 Max with macOS 27.2.1,
after the [first measurement](NATIVE_FIRST_MEASUREMENT_2026-11-28.md) and the
changes it led to. The Mac's screen was most likely locked throughout, by the
owner's account, so nobody saw a frame: these are counts of presents, the same
for both hosts. Not edited after the fact.

## Method

As in the first measurement: `+map de_dust2`, offline, 150 seconds a boot,
alternating, the owner's video settings, FEXCore's defaults. "In the match" is
every ten-second period from the fourth on. Two series of three pairs:

- **A**: the native host as a bare program, with the fast alignment watch.
- **B**: the native host in its own bundle, `local.cs2metal.native`, after the
  check suite had run.

## Presents in the match

| Series | Boot | Mean per period | Lowest and highest period |
| --- | --- | --- | --- |
| A | Native 3 | none | never presented: see below |
| A | Rosetta 3 | 853 | 621 to 978 |
| A | Native 4 | 878 | 834 to 939, six periods only |
| A | Rosetta 4 | 957 | 847 to 985 |
| A | Native 5 | 822 | 597 to 968 |
| A | Rosetta 5 | 960 | 857 to 999 |
| B | Native 6 | 836 | 608 to 972 |
| B | Rosetta 6 | 963 | 847 to 999 |
| B | Native 7 | 862 | 780 to 922 |
| B | Rosetta 7 | 840 | 672 to 991 |
| B | Native 8 | 927 | 825 to 980 |
| B | Rosetta 8 | 875 | 635 to 967 |

Over series B the native host's mean is 875 presents a period and the Rosetta
host's 893: two percent apart, where two boots of the same host differ by more.
Neither host is shown faster. Both reach the match in the second period.

A boot of 560 seconds of the native host stayed in the match for nine minutes,
645 to 969 presents a period, and quit cleanly.

## The starts that never presented

Native 3 sat idle for its whole 150 seconds, and native 4 for its first minute.
So had three boots earlier in the day, one of them taken for a hang of
FEXCore's disk cache. Each was MoltenVK compiling the game's pipeline cache for
Metal again, with Metal's own cache of compiled shaders empty. Metal keys that
cache by the application's bundle identifier, and a program outside a bundle
shares one cache with every other such program; the check suite's Vulkan test
is one, and each of these starts followed a run of the check suite. In a bundle
of its own the native host kept its cache: series B ran straight after the
check suite, and all three native boots presented in the second period.

## Where the main thread's time goes

One sample of three seconds in the match, native host, the game's main thread.
The shares are approximate, counted from the sampler's call tree:

| Where | Share of the thread's samples |
| --- | --- |
| Translated game code | about 80% |
| Linux system calls, almost all `futex` wake and wait and `epoll_wait` | about 20%, waits included |
| Host calls: Vulkan, SDL, Steam, the clocks | about 4% |

Host calls are too small a share for recording Vulkan commands on the guest's
side to matter on this thread; the translation of the game's own code is what
is left to gain from.

## What is not known

- Whether the picture is right, and whether keyboard, mouse, and sound work:
  the owner has to sit at the Mac.
- How the hosts compare with the screen unlocked and Game Mode offered.
- Anything about a real match: this is bots on one map, nobody playing.
