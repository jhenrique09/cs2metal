# Decision: a native arm64 host, without Rosetta

## Status

Accepted on 28 November 2026 by the project owner ("vamos nos livrar do rosetta"),
for the `native` branch. It reopens option B of the
[Rosetta horizon decision](ROSETTA_HORIZON_DECISION.md), which stays in force on
`main`: the Rosetta host keeps working and keeps being what the owner plays with
until the native host is at least as good. The research behind it is the
[native route study](NATIVE_ROUTE_STUDY_2026-11-28.md).

## Context

The host runs translated by Rosetta 2, and so do MoltenVK, SDL, and the Steam
client library inside it. Apple states that macOS 27 is the last general-purpose
Rosetta release. Measurements on `main` put the limit of a match on the game's
own code, translated, and on a driver that runs translated too
([performance measurements](PERFORMANCE_AB_2026-11-27.md)).

Two things changed since the horizon decision, which judged an own translator
"a much larger project than the host itself":

- **A translator exists that can be embedded.** FEX-Emu's FEXCore (MIT) is a
  library with a frontend interface, and Valve ships FEX to run x86-64 Linux
  games on Arm, the Steam Frame among them. A port of FEXCore to macOS exists
  (AArchX, LGPL-2.1-or-later), and on 28 November 2026 a spike ran a static
  x86-64 Linux program through it in a native arm64 process on this Mac
  ([study](NATIVE_ROUTE_STUDY_2026-11-28.md), `spikes/native-fex`).
- **macOS has public kernel support for translators.** Since macOS 26:
  `posix_spawnattr_set_4k_page_size_np`, `os_set_custom_x18_abi_enabled`,
  `os_cross_arch_is_supported`, and a per-thread hardware TSO switch,
  `thread_set_x86_64_compat`. The 4 KiB page size, hardware TSO, and a soft page
  zero are granted only to a process holding
  `com.apple.developer.cross-architecture-support`, a restricted entitlement
  that needs a paid Apple developer team and a provisioning profile.

## Decision

Build a second host, for `aarch64-apple-darwin`, on the `native` branch:

1. **The engine is FEXCore**, linked into the host, ported to macOS by AArchX's
   patch and cs2metal's own patches on top (`tools/fex-build.sh`,
   `native/fex/`).
2. **The Linux system call layer is the one the Rosetta host has.** FEXCore
   hands every guest `syscall` to a frontend handler, which answers it with
   `cs2metal-linux`. The guest keeps the rebuilt glibc 2.31 and its own ld.so.
3. **Every library with a macOS arm64 build and a C interface runs native**,
   reached from guest code through FEXCore's thunk instruction, which calls a
   host function with the guest's registers in memory: SDL 3, the Vulkan
   loader and MoltenVK (or KosmicKrisp), and the Steam client library. Each
   call's arguments are moved from the x86-64 System V convention to AAPCS64.
4. **Everything else stays guest code**, translated: Valve's own modules, which
   exist only for x86-64, and the open-source libraries the game ships whose
   interfaces are C++ (V8) or that are not on any hot path yet. The
   [study](NATIVE_ROUTE_STUDY_2026-11-28.md) lists which could follow.
5. **No guest code is changed.** T-001 and the GS bridge are not needed: the
   guest's `fs` base is a register of the translator.

## Consequences

- The transform registry gains nothing: a translator that reads guest code as
  data is not a transform of it, and nothing is rewritten in memory.
- The host must map 4 KiB-aligned ELF segments on 16 KiB host pages, by copying
  where the alignment differs, and keep the guest's protections in a table of
  its own, since the host's cannot be finer than 16 KiB.
- Without the entitlement, x86's memory order is kept in software, with
  acquire loads and release stores; AArchX measures about 17% of a threaded
  workload for it. With the entitlement it is the processor's. Asking for it
  is the owner's step: it needs a paid developer team, which this Mac does not
  have signing identities for today. Since 2 December 2026 a host signed with
  `tools/host-entitle.sh` uses the processor's order
  ([measurement](HARDWARE_TSO_MEASUREMENT_2026-12-02.md)).
- Performance against the Rosetta host is **UNKNOWN** until the game runs. The
  native host becomes the default only when an alternating series of boots
  shows it at least as fast.
- The Rosetta host on `main` is unchanged, and its Rosetta-specific code stays
  where it is.
