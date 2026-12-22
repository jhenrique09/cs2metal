# The C library on the main thread in a match, 22 December 2026

## Status

Measured on 22 December 2026 on the owner's Apple M1 Max, macOS 27.2, on a
display of 2560 by 1440 at 165 Hz, with the native arm64 host built from the
checkout at commit `d32160d`, FEXCore at commit `1c4f04b7` with the macOS
port's patch and the patches of `native/fex/`. One boot, offline, with
`-insecure`, under the authorization in `AGENTS.md`, at the owner's video
settings. It answers the owner's question of that day: are the two items the
backlog holds for the guest's C library worth doing, for the main thread in a
match? Not edited after the fact.

## Answer

No. Together they hold 3.4% of the main thread's processor time in a match,
and what a change could take back is about one part in a hundred of it: a
tenth of a millisecond of a frame of 13, where two boots of the same build
differ by more than a millisecond. One is a series of patches to the most
delicate code of the dynamic linker, the other a transform of guest code with
its registry entry, decision and counter. The copies leave the
[backlog](FUTURE_WORK.md); the thread-local fix stays there with these figures
and the backport another distribution carries.

## Method

`+map de_dust2`, nine bots, a match of two minutes, with the guest profile on
(`CS2METAL_GUEST_PROFILE`): a sampler stops each running guest thread about
every millisecond and counts the guest address it is at. The profile's file
holds totals, so a copy was taken every five seconds, and the figures are the
difference between the copy at the match's start and the last: 110 seconds,
175,105 samples, 61,496 of them on the main thread. Each ten-second period of
the match presented 614 to 954 frames, with medians of 10.5 to 15.6 ms, as
boots without the profile do. Samples were summed by the function of the
rebuilt glibc they fall in, and inside `memmove` by the branch of the function,
which is chosen by the length of the copy.

## What the C library holds

| Where | Main thread | All guest threads |
| --- | --- | --- |
| The rebuilt glibc, its six libraries | 4.9% | 3.7% |
| `memmove` (the AVX variant glibc selects) | 1.6% | 1.2% |
| `memset` | 0.6% | 0.5% |
| `__tls_get_addr` and what its slow path calls | 1.2% | 0.9% |
| `libm` | 0.6% | 0.3% |

## Thread-local access after `dlopen`

glibc bug 19924 is there as the [profile of 28 November](NATIVE_LIBRARY_SHARES_2026-11-28.md)
found it: most calls of `__tls_get_addr` leave by its slow path. Of the 1.2%,
the three functions of the slow path hold 0.7%, and the function itself 0.5%,
most of it at its entry, which the fixed function runs too. The fix would take
back 0.7 to 0.9% of the main thread's processor time.

It is not taken up now. Upstream's fix (commit `d2123d68`, "elf: Fix slow tls
access after dlopen") was written in one series with the fixes of the races
between `dlopen` and thread-local access, glibc bug 19329, which 2.31 does not
have either (REPORTED: the
[series](https://sourceware.org/pipermail/libc-alpha/2021-April/124977.html)).
It is code that fails rarely and badly, and the gain is one no measurement of
frames here can show. Debian's 2.31, which the rebuilt library is, has no
backport, so the game pays the same on Linux. Red Hat carries one for glibc
2.28, and later patches of the same package cite the fix again (REPORTED:
[`glibc-RHEL-2122.patch`](https://git.almalinux.org/rpms/glibc/src/branch/c8s/glibc-RHEL-2122.patch)):
that series, with what it stands on, is the model a backport to 2.31 would
follow. A runtime with a glibc that has the fix brings it for nothing.

## Long copies

The backlog asked for a count of copies by length. Where the samples of
`memmove` fall answers it, on the main thread:

| Length of the copy | Share of `memmove`'s samples |
| --- | --- |
| Under 32 bytes | 35% |
| 32 to 256 bytes, and the function's entry | 5% |
| Over 256 bytes, in the function's loops of vector loads and stores | 60% |
| Over 4 KiB, by `rep movsb` | under 1% |

So long copies hold 1.0% of the main thread's time, in loops of 32-byte loads
and stores that FEXCore translates into pairs of 16-byte ones: the work a
native `memmove` does, with the upper halves kept in the thread's state. A
host call would save a part of that 1.0%, and nothing of the short copies,
which a call would make slower. It is not taken up.

Not tried: glibc's own tunables, which can make it select the SSE2 variants or
`rep movsb` for every length. They change which variants of `libm` run too,
and the ceiling is the same 1.0%.

## What follows

The main thread's time in a match is in the game's own translated modules,
the busiest of which holds a quarter of it; the C library is not where a
frame is to be gained.
