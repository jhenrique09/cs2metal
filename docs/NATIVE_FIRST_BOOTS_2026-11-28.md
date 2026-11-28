# The first boots of the native arm64 host, 28 November 2026

## Status

A dated record of the first ten client boots of the
[native arm64 host](NATIVE_HOST.md), on 28 November 2026, on an M1 Max with macOS
27.2.1. Every boot was offline (`-insecure`), through `cs2metal run`, which
verified the installation against its baseline first (3131 files, no
difference). Not edited after the fact.

## Result

The tenth boot reached the game's main menu: the game loaded its background map
through its own listen server, connected its client to it, and ran its main loop
for six minutes in an arm64 process with no Rosetta, its x86-64 code translated
by FEXCore. On SIGTERM it quit through its own shutdown, with status 0.

Running natively on the way there:

- the Steam client library, the arm64 slice of the owner's `steamclient.dylib`:
  the game's `SteamAPI_Init` succeeded, its Steam context reported a logged-on
  user, and Steam's networking sockets initialized;
- SDL 3 for macOS, 1270 of the game's 1302 SDL functions bound, with sound at
  44.1 kHz through CoreAudio;
- the Vulkan loader and MoltenVK, which made the device on the M1 Max.

Not yet established: whether frames reach the screen. Two screen captures during
the main menu came out black over the game's window; no present was counted,
since the Vulkan trace was off. Performance was not measured.

## What each boot found

| Boot | Reached | Stopped at | Fix |
| --- | --- | --- | --- |
| 1 | ld.so loading the game's libraries | A system call per 16 KiB host page when the game reserved and released large ranges | Settle a range's inner pages with one call, the edges one by one |
| 2 | The Vulkan device; Steam, SDL, and Vulkan bridges bound | A guest thread stuck on a read through a pointer of -1 | (found in boot 3) |
| 3 | The same, with every host call traced | The same | A shared file mapping whose length is not a multiple of 16 KiB was refused, so the game's mapping failed and it read through the failure value; such a mapping is now made up to the host page that holds the end of the file |
| 4, 5 | `vkCreatePipelineCache` | MoltenVK compiling the pipeline cache's Metal libraries, minutes for a binary at a new path | None: a longer boot |
| 6 | Past the pipeline cache | The alignment watch took a thread that only took page faults reading a mapped file for a stuck one | A thread is stuck only with the same instruction and the same fault address |
| 7, 8 | The UI's text libraries | A misaligned store that the watch saw, but whose probe was judged by the exception state of the signal's own delivery | The probe uses the exception state the watch recorded |
| 9 | Networking, Steam Audio, sound, localization | A stale alignment fault taken for a stuck one | Two samples in a row for an alignment fault, three failed probes before a fault is fatal |
| 10 | The main menu | SIGTERM: a clean quit | — |

By the tenth boot the alignment watch had rewritten a few hundred misaligned
ordered accesses in translated code, each once.

## What is next

1. Count presents with `CS2METAL_VULKAN_TRACE=1`, and find why the captures are
   black.
2. Then measure: the main menu's frame rate and a match with bots, against the
   Rosetta host in alternating boots.
