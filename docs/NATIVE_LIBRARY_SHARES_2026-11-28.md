# Which libraries the native host's time goes to, 28 November 2026

## Status

A dated record, measured on 28 November 2026 on an M1 Max with macOS 27.2.1, to
answer the owner's question: is it worth running Steam Audio, or any other
library the game ships, as native arm64 code on the
[native host](NATIVE_HOST.md)? Not edited after the fact.

## Answer

No. The open-source libraries the game ships hold about 1% of the processor
time of its threads, all of them together. Valve's own modules, which exist
only as x86-64 code, hold 64%. And the game's Steam Audio is not a build anyone
else can make.

## Method

One boot of the native host, offline, `+map de_dust2`, 170 seconds, with the
guest profile on (`CS2METAL_GUEST_PROFILE`, added for this): a sampler stops
each running guest thread every millisecond and counts the guest address it is
at, or the host function when it is outside translated code.
`tools/guest-profile.py` sums the samples by the file each address was mapped
from. 204,272 samples; the boot presented 600 to 1000 frames in each ten-second
period of the match, as boots without the profile do.

The profile counts the game's own threads only. Threads that native libraries
start for themselves (Metal's, CoreAudio's, the Steam client's) are not in it.
It covers the whole boot, the loading of the map included.

## Where the game's threads spend their time

| Where | Share of the samples |
| --- | --- |
| Valve's engine and game modules, 33 of them, translated | 63.6% |
| MoltenVK and Metal, native, in host calls | 9.7% |
| Kernel calls: waits and wakes, file reads | 8.4% |
| Code that is in no file: host call entries, the system call stub, V8's generated code | 4.1% |
| Other macOS system libraries | 4.0% |
| The guest's C library (glibc, rebuilt), translated | 3.9% |
| FEXCore translating code | 3.6% |
| The host's system call layer and host call marshalling | 1.2% |
| Steam Audio, `libphonon.so`, translated | 0.6% |
| FFmpeg and libvpx, translated | 0.4% |
| V8's own code, translated | 0.2% |
| mpg123, translated | 0.1% |
| The text libraries (FreeType, Fontconfig, Cairo, Pango), translated | 0.1% |
| SDL and the Steam client library, native | 0.2% |

The five busiest of Valve's modules are the scene system (11.6%), `libtier0`
(11.1%, a third of it in a spin wait), the Vulkan render system (10.7%), the
client (8.0%), and the material system (6.1%).

On the main thread alone, which limits the frame, the client and the server
hold 29% of the samples, `libtier0` 8.5%, the C library 4.0%, and no
open-source library as much as 1%.

## Steam Audio

The [route study](NATIVE_ROUTE_STUDY_2026-11-28.md) listed Steam Audio as a
candidate: its public macOS release is universal, and the game's library
reports the same version, 4.4.0. The game's library is not that release:

- The game's `libphonon.so` exports 406 functions of the `ipl` interface; the
  public 4.4.0 release exports 165, on Linux and macOS alike.
- Valve's audio module imports 164 of them. 87 are not in the public 4.4.0
  release, and 72 are not declared in the public header of Steam Audio's main
  branch either, read the same day: they belong to a build Valve has not
  published.
- The two sets share their objects: a public function makes what an
  unpublished one takes. So the public half cannot run native beside a
  translated other half.

It stays translated. At 0.6% of the processor time there was little to gain.

## The other libraries

| Library | Share | Verdict |
| --- | --- | --- |
| FFmpeg, libvpx | 0.4%, while a movie plays | Not worth a bridge |
| mpg123, Vorbis | 0.1% | Not worth a bridge |
| FreeType, Fontconfig, Cairo, Pango, HarfBuzz, GLib | 0.1% | Not worth a bridge |
| glibc: `memmove` and `memset` | 1.5% | A host call costs more than a short copy; recorded in the [backlog](FUTURE_WORK.md) |
| glibc: the slow path of `__tls_get_addr` | 0.8% | glibc bug 19924, fixed upstream in 2.39; a backport is recorded in the backlog |
| glibc: `libm` | 0.2% | Not worth it |

## What follows

What is left to gain on the native host is in how FEXCore translates Valve's
own code, two thirds of the time, and in the waits between the game's threads;
not in which libraries run native. The libraries that matter were already
native: the Vulkan driver, SDL, and the Steam client.
