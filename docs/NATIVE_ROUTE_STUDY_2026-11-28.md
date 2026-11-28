# Study: the native arm64 route, 28 November 2026

## Status

A dated record, written on 28 November 2026 at the owner's request, for the
[native route decision](NATIVE_ROUTE_DECISION.md). Facts from other projects are
**REPORTED** from their own pages or code, read that day; what ran on this Mac
(an M1 Max, macOS 27.2.1) is **MEASURED**. Not edited after the fact.

## The question

Can the game run in a native arm64 process, with no Rosetta: its x86-64 code
translated by a translator the host carries, and every open-source library it
uses replaced by the same library built for arm64?

## What the game ships

The game's `game/bin/linuxsteamrt64` and `game/csgo/bin/linuxsteamrt64` hold 61
files. By origin:

| Group | Modules | Arm64 build | Route |
| --- | --- | --- | --- |
| Valve's engine and game modules | 31, among them the launcher, `libtier0`, `libengine2`, `libclient`, `libserver`, the render, sound, physics, and Panorama systems | None exists for Linux or macOS | Translated |
| SDL 3 | `libSDL3.so.0`, SDL 3.5 | SDL 3 for macOS, universal | Native, already substituted on `main` |
| The Vulkan loader | Not shipped, the system's | The Vulkan SDK's, universal, with MoltenVK and KosmicKrisp | Native, already substituted |
| The Steam client library | `~/.steam/sdk64/steamclient.so`, loaded by the game's `libsteam_api.so` | The owner's macOS `steamclient.dylib`, universal | Native, already substituted |
| FFmpeg 4.3 | `libavcodec.so.58`, `libavformat.so.58`, `libavutil.so.56`, `libswscale.so.5`, `libavresample.so.4` | Buildable from source, same version | C interface: can follow, for movies only |
| libvpx 1.10 | `libvpx.so.6` | Buildable from source, same version | C interface: can follow, for movies only |
| Xiph and mpg123 | `libogg`, `libvorbis` 1.3.7, `libvorbisenc`, `libvorbisfile`, `libmpg123` | Buildable or from Homebrew | C interface: can follow |
| Text | `libfreetype.so.6`, `libfontconfig.so.1`, `libcairo.so` 1.15, `libpango-1.0` 1.42, `libpangoft2-1.0` | Buildable | C interfaces built on GLib objects and callbacks: later |
| Steam Audio | `libphonon.so`, Steam Audio 4.4 | Steam Audio's own macOS release is universal; open source since 2024 (REPORTED) | C interface: a candidate, it runs every audio frame |
| V8 | `libv8.so` and its six companions, a custom build, under Valve's `libv8system.so` | V8 builds for arm64, but this is Valve's build | C++ interface: stays translated |
| Valve's builds of open projects | `libsteamnetworkingsockets.so`, `libsteam_api.so`, `libsteamaudio.so` | Not the same build | C++ interfaces or Valve's own: translated |
| The guest's runtime | glibc 2.31 (rebuilt), libstdc++, libgcc_s | Not applicable: the guest's C and C++ ABI | Translated |

So the hot paths that can run native are the ones `main` already bridges: the
window, input and sound (SDL), the Vulkan driver, which takes 17% of a match's
processor time ([performance measurements](PERFORMANCE_AB_2026-11-27.md)), and
Steam. The game's own code, where a match spends most of its time, has no arm64
build anywhere and must be translated.

## Other games with the same binaries for arm64

- **Dota 2**, Valve's other Source 2 game on macOS, runs under Rosetta on Apple
  silicon: no native arm64 build is announced, and its macOS client renders with
  Vulkan over MoltenVK (REPORTED, Valve's issue tracker and community pages).
  Its modules are a different branch of the engine in any case, not
  interchangeable with this build's.
- **The Steam Frame**, Valve's Arm headset, runs Counter-Strike 2's x86-64 Linux
  build through FEX, forwarding Vulkan and other system libraries to native
  ones (REPORTED, Steamworks documentation). No arm64 build of the game is
  listed; only some third-party games ship one (Factorio, 11% faster than under
  FEX by its developer's measure, REPORTED).
- **Valve's arm64 binaries for macOS** are the Steam client and its
  `steamclient.dylib`, universal since 2025 (MEASURED: both slices present on
  this Mac).

No game ships arm64 builds of the modules that matter. The native route has to
translate them.

## The translator

| Candidate | Fit |
| --- | --- |
| FEX-Emu's FEXCore | A library with a frontend interface (system calls, thunks, faults, code invalidation). Runs Counter-Strike 2's Linux build for Valve on the Steam Frame. Linux-only upstream, but its Windows frontends made the core independent of Linux. MIT |
| AArchX | An x86-64 to arm64 translator for macOS, of Mach-O programs only. Carries a patch that ports FEXCore to macOS and links it as a second engine. Reports Counter-Strike 2 stopping on an error under its own engine (REPORTED). LGPL-2.1-or-later |
| Box64 | Linux hosts only; wraps host Linux libraries |
| Writing one | The horizon decision's "much larger project" |

FEXCore with AArchX's port is the route.

## Kernel support on macOS 27

A probe (`spikes/native-arm64-probe`), signed ad hoc, on this Mac (MEASURED):

| Feature | Result |
| --- | --- |
| `os_cross_arch_is_supported(OS_CROSS_ARCH_X86_64)` | true |
| `thread_set_x86_64_compat(1)`, hardware TSO for the thread | `KERN_FAILURE` (5): refused without the entitlement |
| `os_set_custom_x18_abi_enabled` | present |
| `posix_spawn` with `posix_spawnattr_set_4k_page_size_np` | `EBADMACHO`: refused |
| A `__PAGEZERO` smaller than 4 GiB | killed at launch |
| `MAP_JIT` memory with `pthread_jit_write_protect_np` | works |

The XNU source (REPORTED) says why: `load_machfile` grants a 4 KiB page map
only to a binary entitled `com.apple.private.4k-pages` or satisfying
`ml_satisfies_x86_64_requirements`, which checks
`com.apple.developer.cross-architecture-support` or its `-unmanaged` twin, and
is fatal on release kernels; the same check grants the soft page zero. Apple's
developer forum (REPORTED) adds that the entitlement is provisioned only to paid
teams, through an App ID with the capability, and that a bare executable cannot
carry it: the host would have to be the main executable of a signed
application bundle.

What follows for the host without the entitlement:

- **16 KiB pages.** The game's ELF segments are 4 KiB-aligned. A file mapping
  whose offset and address do not agree modulo 16 KiB is made by copying into
  anonymous memory. Protections finer than 16 KiB are kept in the host's own
  table; translated code does not need the host's execute permission at all.
- **Software memory order.** FEXCore keeps x86's total store order with
  acquire loads and release stores (FEAT_LRCPC and FEAT_LRCPC2, both present on
  the M1 Max, MEASURED). AArchX measures about 17% of a threaded workload for
  it (REPORTED).
- **No memory below 4 GiB.** The game is position independent and asks for no
  low addresses, so this costs nothing.

## The spike

`spikes/native-fex`: a harness of 250 lines that links FEXCore, maps a static
x86-64 Linux ELF by copying, builds its stack, and answers `write` and
`exit_group`. Built with `tools/fex-build.sh` and the spike's `build.sh`
(MEASURED, 28 November 2026):

- The harness is a native arm64 Mach-O; Rosetta does not run.
- The guest prints through `write`, computes `fib(90)` in integer code and a
  million SSE double multiplications correctly, and exits with the status it
  computed, in 8.7 ms including the translation.
- One wrong result: x87 values held across a `syscall` in inline assembly read
  back as zero. Compiled code never holds x87 values across a call, so this
  does not block the game; it is noted for the frontend's handler, which should
  learn why.

## What stands between the spike and the game

1. A frontend inside the host: FEXCore's context, a FEXCore thread per guest
   thread (`clone`), the system call handler calling `cs2metal-linux`, the HLT
   exit, faults, and code invalidation on `mprotect` and `munmap`.
2. The system call layer built for arm64: its memory calls on 16 KiB pages,
   `arch_prctl` writing the translator's `fs` base, the vDSO's functions as
   guest code that makes system calls, and no GS bridge.
3. The bridges' entries as thunks, with each call's arguments moved between the
   two conventions, and the guest callbacks the bridged libraries make (SDL's
   audio stream, Vulkan's) run in a nested translator frame.
4. Then a boot of the dedicated server, then the client.
