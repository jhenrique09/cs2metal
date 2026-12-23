# cs2metal documentation

This directory holds the architecture, decision records, implementation plan,
research, and policies of cs2metal, a host that runs the native Linux build of
Counter-Strike 2 on Apple silicon Macs. It is tracked in the same repository as the
code. It began as a separate repository and was merged, with its history, on
26 November 2026.

## Where to start

| If you want to | Read |
| --- | --- |
| Play | The app from the [releases](STANDALONE_APP.md), or [getting started](GETTING_STARTED.md) from a checkout, then the risk in the [policy](ANTI_CHEAT_AND_INTEGRITY_POLICY.md) |
| Know what works today | [The client, playable offline](CLIENT_PLAYABLE_2026-11-27.md) and [online play](ONLINE_PLAY_2026-11-27.md) |
| Understand how it works | [Architecture](ARCHITECTURE.md), then the three bridges: [SDL](SDL_BRIDGE.md), [Vulkan](VULKAN_BRIDGE.md), [Steam](STEAM_BRIDGE_DESIGN.md) |
| Know why it is built this way | The [decision records](#decision-records) |
| Contribute | `CONTRIBUTING.md` and `AGENTS.md` at the repository root, then the [implementation plan](IMPLEMENTATION_PLAN.md) |

## Current documents

These describe the project as it is and change with it.

| Document | Purpose |
| --- | --- |
| [The CS2 Metal app](STANDALONE_APP.md) | The standalone app people download: setup, updates of the game and of itself, the start through LaunchServices, signing, languages, testing. |
| [Getting started](GETTING_STARTED.md) | Setting up, starting, updating, and removing the game with `install.sh`, `build.sh`, `run.sh`, and `create-shortcut.sh`; where everything is kept; what to do when something goes wrong. |
| [Architecture](ARCHITECTURE.md) | Layers, process model, dynamic linking, the transform registry, the bridge, the system call layer, the installation overlay, the substitution table, diagnostics. |
| [The SDL bridge](SDL_BRIDGE.md) | Window, keyboard, mouse, and sound: how the game's SDL calls reach SDL 3 for macOS, and what differs between the two. |
| [The Vulkan bridge](VULKAN_BRIDGE.md) | How the renderer's Vulkan calls reach MoltenVK, what the bridge adjusts, and the pacing trace. |
| [The native arm64 host](NATIVE_HOST.md) | On the `native` branch: the host built for arm64 with FEXCore as its CPU, how each part of the Rosetta host maps to it, guest memory on 16 KiB pages, host calls, and two macOS behaviors a translator must work around. |
| [Roadmap to the first frame](ROADMAP.md) | The ordered steps from an empty Mac to the game's startup screen, as they were taken: what was installed, built, and probed, in which order. The goal is met; kept as the record of the path. |
| [Implementation plan](IMPLEMENTATION_PLAN.md) | Milestones M0 to M9, their gates and evidence, safety boundary, risks; what is next. |
| [Anti-cheat, integrity, and legal policy](ANTI_CHEAT_AND_INTEGRITY_POLICY.md) | The risk and who accepts it, the rules that never bend, distribution and licensing. |

## Decision records

| Decision | Status |
| --- | --- |
| [The Linux build is the baseline](LINUX_BUILD_BASELINE_DECISION.md) | Accepted, 26 November 2026. |
| [Thread-local storage under Rosetta](TLS_UNDER_ROSETTA_DECISION.md) | Accepted, 27 November 2026: rewrite `fs` prefixes to `gs` in private mappings and swap GS at the boundary; applied at `mmap` under the libc route. |
| [Stay on Rosetta for now](ROSETTA_HORIZON_DECISION.md) | Accepted, 27 November 2026: a research prototype on Rosetta; no arm64 translator work; Rosetta-specific code isolated. |
| [Built releases of the app are distributed](RELEASE_DISTRIBUTION_DECISION.md) | Accepted, 28 November 2026: CS2 Metal.app on GitHub releases, with the hosts, glibc, FEXCore, SDL 3, and MoltenVK; nothing of Valve's. |
| [The app runs the game on the native host only](NATIVE_APP_DECISION.md) | Accepted, 28 November 2026: no Rosetta in the app, online allowed, the Steam overlay on. |
| [How the guest gets its C library](LIBC_ROUTE_DECISION.md) | Accepted, 27 November 2026: glibc 2.31 rebuilt with one system call slot, with its own ld.so (route C); the host is a Linux system call layer. |
| [Linux fixtures are rebuilt, not tracked](FIXTURES_DECISION.md) | Proposed, 27 November 2026, in effect for C1: track sources, expected outputs, and checksums; build in the pinned SDK image. |
| [Steam bridge design](STEAM_BRIDGE_DESIGN.md) | Accepted, 27 November 2026, after probes H-1 and H-2 passed: keep the game's own Linux `libsteam_api.so` and bridge it to the macOS client library, so only Valve's code handles identity and licences. |
| [An opt-in online launch](ONLINE_LAUNCH_DECISION.md) | Accepted, 27 November 2026: the launcher accepts `-online`, which leaves `-insecure` out, and automated boots never use it. Its default, offline, was replaced the same day by the decision below. |
| [The launcher starts online by default](ONLINE_DEFAULT_DECISION.md) | Accepted, 27 November 2026: `run.sh` starts the game without `-insecure`, at the player's own risk; `run.sh -offline` and `run-offline.sh` pass it; automated boots are always offline. Replaces the default of the decision above. |
| [A native arm64 host, without Rosetta](NATIVE_ROUTE_DECISION.md) | Accepted, 28 November 2026, for the `native` branch: FEXCore translates the game's code in an arm64 host; SDL, Vulkan, and Steam run native through thunks. The Rosetta host stays on `main`. |
| [The shortcut may be added to Steam's library](STEAM_SHORTCUT_DECISION.md) | Accepted, 27 November 2026: `create-shortcut.sh --steam` adds one entry to Steam's list of non-Steam games, only when asked, only while Steam is not running, keeping a copy of the file. |
| [The Vulkan driver is MoltenVK built from a pinned commit](MOLTENVK_BUILD_DECISION.md) | Accepted, 30 November 2026: the SDK's MoltenVK 1.4.2 draws the game without the colour of its textures; `tools/moltenvk-build.sh` builds commit `5189f8de` for `build.sh` and the app. |
| [Give a texture ShaderWrite only when it is first bound as storage](SHADER_WRITE_DEFERRAL_DECISION.md) | Accepted, 1 December 2026: a patch of the pinned MoltenVK keeps Apple's lossless compression on the storage-usage targets the game never writes so, 7% of a frame's GPU time; `MVK_CONFIG_DEFER_SHADER_WRITE=0` turns it off. Narrowed to colour attachments on 15 December 2026. |
| [A rendering goes on in the Metal render pass of the one before it](RENDER_PASS_MERGE_DECISION.md) | Accepted, 21 December 2026: a patch of the pinned MoltenVK leaves a Metal render pass open for the next rendering when it draws to the same attachments, loads them, and only state and barriers of other images lie between. 124 renderings a frame make 76 passes. |
| [An indirect count is converted before the Metal render pass begins](INDIRECT_COUNT_DECISION.md) | Accepted, 22 December 2026: a patch of the pinned MoltenVK converts the indirect buffers of draws that take their count from a buffer before the render pass begins, where the driver ended the pass at each such draw and began another. 113 passes a frame become 96. |
| [A submission is committed to Metal in parts](COMMAND_BUFFER_PARTS_DECISION.md) | Accepted, 22 December 2026: a patch of the pinned MoltenVK commits what a `vkQueueSubmit` has encoded once it holds eight render passes, between command buffers. The GPU starts on a frame while the rest is encoded, and Apple's driver no longer idles it after eighty render passes in a row. 164 frames a second become 194 at the owner's settings; `MVK_CONFIG_COMMIT_AFTER_RENDER_PASSES=0` turns it off. |
| [The driver keeps its conversions of shaders in files](SHADER_CONVERSION_CACHE_DECISION.md) | Accepted, 22 December 2026: a patch of the pinned MoltenVK writes each conversion of SPIR-V to Metal Shading Language to a file under `~/cs2-metal/data/pipelines/conversions` and reads it in later runs, and the replay of the record fills the directory for a new driver. A session converts 15 to 25 shaders where it converted five hundred, and 1 to 6 pipelines are made late where 27 to 92 were. The files stay on the Mac; `MVK_CONFIG_SHADER_CONVERSION_CACHE_DIR=` set to nothing keeps none. |
| [The host can keep FEXCore's translations from one run to the next](TRANSLATION_CACHE_DECISION.md) | Accepted for the host, 22 December 2026: with `CS2METAL_TRANSLATIONS` naming a directory, FEXCore's disk cache keeps each translated block in a file, in a directory of the host's build, and a later run loads it instead of compiling. Two patches of FEXCore and the frontend naming whole mappings make it work. The launcher asks for it, by the owner's decision of the same day, and keeps them in `~/cs2-metal/data/translations`. |
| [The app carries the game's icon](GAME_ICON_DECISION.md) | Accepted, 29 November 2026: `launcher/artwork/game-icon.png`, the one game file tracked. |
| [The app keeps a copy of the installed build's depot manifests, and works around lost ones](DEPOT_MANIFESTS_DECISION.md) | Accepted, 2 December 2026: copied out of Steam's `depotcache` after each job and put back before the next; when one is lost anyway, steamcmd's app manifest is set aside and every file checked (issue #7). |

## Research and dated records

In the order they were written. A dated record is not rewritten: a later one
corrects it and links back.

| Document | Summary |
| --- | --- |
| [Feasibility research, 26 November 2026](FEASIBILITY_RESEARCH_2026-11-26.md) | Prior art, what is known about the Linux build, platform facts, open questions Q-1 to Q-9. |
| [Rosetta segment probe, 26 November 2026](ROSETTA_SEGMENT_PROBE_2026-11-26.md) | No `fs` base is possible under Rosetta; the GS swap works at 520 ns per pair on an M1 Max. |
| [Code scan of the Steam Linux Runtime, 27 November 2026](CODE_SCAN_RUNTIME_2026-11-27.md) | `cs2metal tls scan` matches `objdump` exactly on five runtime libraries; no `fs` access lies outside the unwind tables, even in glibc's assembly. |
| [Steam client probe, 27 November 2026](STEAM_CLIENT_PROBE_2026-11-27.md) | The macOS client library has an x86-64 slice and exports the expected boundary: hypothesis H-1 holds. |
| [Vulkan requirements research, 27 November 2026](VULKAN_REQUIREMENTS_RESEARCH_2026-11-27.md) | The 71 extensions the CS2 renderer names, against MoltenVK and KosmicKrisp; what the game configuration requires; what is still unmeasured. |
| [The CS2 Linux build, inventoried and scanned, 27 November 2026](LINUX_BUILD_INVENTORY_2026-11-27.md) | Q-1 to Q-5 answered: a PIE launcher, 710 glibc symbols, dynamic TLS only. 17,733 of 17,734 `fs` accesses inside FDEs are the canary, but FDEs cover 48.8% of the code and `libtier0.so` has 10 real thread-pointer reads outside them. |
| [Code discovery beyond the unwind tables, 27 November 2026](CODE_DISCOVERY_2026-11-27.md) | Recursive descent proves 91.9% of the build's code, reaches libtier0's 10 thread-pointer reads and no data; all 61 modules can be rewritten mechanically. |
| [Vulkan drivers measured on the Mac, 27 November 2026](VULKAN_DRIVER_MEASUREMENT_2026-11-27.md) | MoltenVK presents from an x86-64 process under Rosetta 2 (Q-6); the SDK's KosmicKrisp is arm64 only. Of the Linux renderer's 68 device extension names MoltenVK offers 33; both drivers report every subgroup operation and BC compression. |
| [Steam app probe, 27 November 2026](STEAM_APP_PROBE_2026-11-27.md) | Partial H-2: the macOS client accepts an x86-64 process as app 730 and answers that the account holds it; it was offline, so the server connection is measured again. |
| [Steam app probe online, 27 November 2026](STEAM_APP_PROBE_ONLINE_2026-11-27.md) | H-2 holds: the connected macOS client serves app 730 to an x86-64 process and answers for the account's licence. Gate 0 passes. |
| [The libc bake-off, 27 November 2026](LIBC_BAKEOFF_2026-11-27.md) | Route B ruled out (a trapped system call costs about 34 µs under Rosetta); route C sends 970 of 975 glibc system call sites through one slot with 20 source lines; route A means 682 functions, about 430 crossing or stateful. |
| [The first engine boot under cs2metal, 27 November 2026](FIRST_ENGINE_BOOT_2026-11-27.md) | As a dedicated server the engine loads 25 modules and SDL3, finishes its Source 2 initialization, starts loading de_dust2, and stops at SteamGameServer_Init: the C4 gate is met, and the Steam bridge is next. |
| [The client's first frames, 27 November 2026](CLIENT_FIRST_FRAMES_2026-11-27.md) | The renderer presents the main menu and a match once `gettimeofday`, the audio callback's contract, and null descriptor sets are right; the roadmap's gate is met. |
| [The dedicated server's ten-minute run, 27 November 2026](DEDICATED_SERVER_RUN_2026-11-27.md) | With sockets emulated, the dedicated server loads a map and runs for ten minutes; roadmap step C5. |
| [The first boots through the Steam bridge, 27 November 2026](STEAM_BRIDGE_BOOT_2026-11-27.md) | The game's own `libsteam_api.so`, unmodified, initializes a game server through the macOS client library; roadmap step D2. |
| [The first client boots, 27 November 2026](FIRST_CLIENT_BOOT_2026-11-27.md) | The client opens its window and creates its Vulkan device; its reading of the first frame is corrected by the next record. |
| [What the client's window shows, 27 November 2026](CLIENT_RENDERING_2026-11-27.md) | Which window shows what, and whether the renderer presents: the correction to the first client boots. |
| [The client, playable offline, 27 November 2026](CLIENT_PLAYABLE_2026-11-27.md) | The owner plays a practice match with keyboard, mouse, and sound at 50 to 80 frames per second; what was fixed for input, the pacing measured, and what stays open. |
| [Online play, as the owner reports it, 27 November 2026](ONLINE_PLAY_2026-11-27.md) | The owner plays casual and competitive matches online, with no VAC ban so far. Reported, not measured; at the player's own risk. |
| [Where the time goes, and what was tried, 27 November 2026](PERFORMANCE_AB_2026-11-27.md) | Samples of a match show the main thread as the limit, an eighth of it in `clock_gettime` system calls, and the GS switches of Vulkan calls costing half of what the driver itself does; the stalls of an online match are first-use pipelines; what each setting and each host change measured. |
| [What the host changes gained, 27 November 2026](PERFORMANCE_HOST_CHANGES_2026-11-27.md) | After the vDSO, the fast system calls, and command recording, the costs the samples showed are a few percent and a frame takes a sixth less processor time; the frame rate at 2560 by 1440 does not move, because the GPU sets it. The renderer's 8,200 to 9,000 Vulkan calls a present by name, and a stall taken apart: four fifths of it is Metal's compiler. |
| [Study: the Vulkan driver in a native arm64 process, 27 November 2026](NATIVE_VULKAN_PROCESS_STUDY_2026-11-27.md) | What serving the game's Vulkan calls from a second, native process would take, what exists to build it from, and what to measure before starting. A study; nothing is built. |
| [KosmicKrisp built for x86-64, measured in the game, 27 November 2026](KOSMICKRISP_X86_64_MEASUREMENT_2026-11-27.md) | KosmicKrisp from upstream Mesa loads in the host under Rosetta 2 and runs the game after one fix to its occlusion queries, at 44% fewer frames than MoltenVK, for a reason not yet found. MoltenVK's MTLEvent semaphores bring no gain. |
| [MoltenVK's main branch, argument buffers, and video settings, 28 November 2026](MOLTENVK_MAIN_AND_SETTINGS_MEASUREMENT_2026-11-28.md) | MoltenVK from its main branch is 4% ahead of the SDK's over eight boots, inside the scatter; without argument buffers the game does not run; no video setting gained frames in one boot each. With the thread trace, no thread is near a whole processor and the GPU is the busiest part. |
| [Study: the native arm64 route, 28 November 2026](NATIVE_ROUTE_STUDY_2026-11-28.md) | Which of the game's libraries have arm64 builds (only those `main` already bridges matter), no other game ships the modules arm64, FEXCore ported to macOS runs x86-64 Linux code in a native process, and what macOS 27 grants a translator without Apple's restricted entitlement: 16 KiB pages and software memory order. |
| [The first boots of the native arm64 host, 28 November 2026](NATIVE_FIRST_BOOTS_2026-11-28.md) | The game reaches its main menu and quits cleanly in an arm64 process without Rosetta, with Steam, SDL, and MoltenVK native; what each of ten boots found and fixed. Frames on screen and performance not yet established. |
| [The native host against the Rosetta host, first measurement, 28 November 2026](NATIVE_FIRST_MEASUREMENT_2026-11-28.md) | In a match with bots the native host presents about 70% of the Rosetta host's frames and reaches the match 40 seconds later; MoltenVK's thread takes half the processor time natively, the game's main thread more; without software memory order the frame rate is near Rosetta's but the game hangs within a minute. |
| [The native host against the Rosetta host, second measurement, 28 November 2026](NATIVE_SECOND_MEASUREMENT_2026-11-28.md) | With the fast alignment watch and a bundle of its own, the native host's presents in a match are within two percent of the Rosetta host's over three pairs of boots, inside the scatter; the starts that never presented were Metal's shader cache, shared by programs outside a bundle; the main thread spends about 80% of its time in translated game code. Nobody has seen the picture yet. |
| [Which libraries the native host's time goes to, 28 November 2026](NATIVE_LIBRARY_SHARES_2026-11-28.md) | A profile of a boot into a match by guest module: Valve's own modules take 64% of the guest threads' processor time, every open-source library the game ships together about 1%, the C library 4%. The game's Steam Audio is a build no public release matches, so it cannot be replaced; no further library is worth running native. |
| [The game drawn without its textures' colour, 30 November 2026](TEXTURE_COLOUR_MEASUREMENT_2026-11-30.md) | The SDK's MoltenVK 1.4.2 samples every material's colour texture as grey, on both hosts and at either shader quality; MoltenVK's main branch and KosmicKrisp draw the game in colour. |
| [KosmicKrisp on the native host, 30 November 2026](KOSMICKRISP_NATIVE_MEASUREMENT_2026-11-30.md) | The SDK's KosmicKrisp, on the native arm64 host, presents 55 to 68 frames a second against MoltenVK's 63 to 116, and stops presenting within a minute on `de_dust2`, three boots of three. |
| [Dark blocks on palm trunks and leaves, 1 December 2026](FOLIAGE_DEPTH_MEASUREMENT_2026-12-01.md) | The trees of `de_mirage` lose pixels in tile-shaped blocks that move with the wind, on MoltenVK and KosmicKrisp alike, with or without shadows, lighting, or fast math: two passes disagree on depth. No vertex shader of the game marks its position invariant; with MoltenVK patched to make it so, the blocks are gone. |
| [A magenta edge with FSR on, 1 December 2026](FSR_EDGE_MEASUREMENT_2026-12-01.md) | With FSR on, the picture's last row and column turn magenta on MoltenVK only: the game samples its bloom targets a little past the part it renders, and an Apple GPU hands out new textures holding magenta where Linux drivers give zeros. With MoltenVK patched to clear new render targets to zero, the edge is gone. |
| [GPU time a frame at a fixed view, 1 December 2026](GPU_TIME_MEASUREMENT_2026-12-01.md) | At a still view of `de_mirage` the GPU limits the frame (7.0 ms, repeatable within 1%). MoltenVK's handling of partial render areas and partial resolves, and the invariant-position patch, cost nothing measurable; the render area option costs 7%; CMAA2 in place of two-sample multisampling saves 11%. |
| [Apple's lossless compression of the game's render targets, 1 December 2026](LOSSLESS_COMPRESSION_MEASUREMENT_2026-12-01.md) | ShaderWrite turns the compression off for colour targets on this GPU (PixelFormatView does not for depth). The game gives ten targets the storage usage and binds one as storage; without ShaderWrite on the others a frame takes 7% less GPU time, which the patch of the [decision](SHADER_WRITE_DEFERRAL_DECISION.md) keeps. |
| [Replaying recorded frames to measure the driver, 1 December 2026](FRAME_REPLAY_MEASUREMENT_2026-12-01.md) | GFXReconstruct records the game only without page guarding, and cannot replay it: the game writes buffer addresses into GPU memory and MoltenVK cannot place buffers at chosen addresses. The fixed-view measurement stays the method. |
| [What the pauses after a map loads are, 1 December 2026](LOAD_PAUSES_MEASUREMENT_2026-12-01.md) | Read from outside the process (`tools/process-probe`, after Recall), the pauses as a map finishes loading and as the player joins a team are the game's own work on its main thread, which runs translated game code and waits for its job threads: not disk, page faults, the translator's compiler or Metal; a busy Mac makes them longer. No change is proposed. |
| [How late the game's input arrives, 1 December 2026](INPUT_DELIVERY_MEASUREMENT_2026-12-01.md) | Not measured: posted input does not reach a game a script starts, which macOS keeps from becoming the active application. The main thread spends 6 to 9 ms a second in SDL's event calls, and `SDL_PollEvent` hands the game nothing; the trace, an injector, an SDK 15.5 build and the update-cycle switch wait for a run with the owner. |
| [The processor's memory order on the native host, 2 December 2026](HARDWARE_TSO_MEASUREMENT_2026-12-02.md) | With the cross-architecture entitlement, `thread_set_x86_64_compat` gives each thread x86's memory order: a litmus test saw none of 1.18 billion messages out of order with it on both threads, thousands without. FEXCore then translates without barriers and the `memorder` fixture still passes; memory-heavy x86 code runs 4 to 12% faster, and in two pairs of boots on a busy Mac the game presented 13% and 19% more frames, without the hang it has with no memory order. |
| [How late the game's input arrives, second measurement, 1 December 2026](INPUT_DELIVERY_SECOND_MEASUREMENT_2026-12-01.md) | With the owner's own input, a host linked with the macOS 27 SDK hands the game mouse and key events 5 to 7 ms after them at the median (0 to about 17 ms), as delivery once a display update at 60 Hz would; the main thread spends 9 to 23 ms a second taking them. The app is linked with the 15.5 SDK, so AppKit's update cycle does not apply to it; no change is made. |
| [Weapon finishes drawn black, 15 December 2026](SKIN_FLICKER_MEASUREMENT_2026-12-15.md) | Two of the project's own doings: the driver patch that defers ShaderWrite made finishes flash, and pipelines left to the background lost the one painting of a finish. Both narrowed; the frame rate is unchanged. |
| [What holds the frame rate at a still view, and merging renderings, 21 December 2026](RENDER_PASS_MERGE_MEASUREMENT_2026-12-21.md) | At the lowest settings the GPU limits the frame and the resolution does not matter (issue #16): the game makes 124 renderings a frame, each a Metal render pass with a fixed cost, 58 of them for the interface. Merged where they share attachments, a frame takes 17% less GPU time and the picture is the same. |
| [A frame's GPU time pass by pass, and indirect counts ahead, 22 December 2026](INDIRECT_COUNT_MEASUREMENT_2026-12-22.md) | With the GPU's timestamps on every Metal pass: a frame is 113 passes, most of its GPU time their fixed cost, and nine draws with a count end a render pass each and begin another. Converted ahead, a frame takes 24% less GPU time and the picture is the same; the main thread's translated code then limits the frame on an M1 Max. |
| [A frame on the processor call by call, and asking a kqueue without waiting, 22 December 2026](EPOLL_POLL_MEASUREMENT_2026-12-22.md) | With every system call and Vulkan call of a frame timed: the main thread, the render thread, and the GPU each take about 4 ms, one frame in three carries a simulation tick, and twelve times a frame the game asks an epoll descriptor what is ready through a `kevent` that takes 11 µs. Through `kevent64` and its immediate scan the answer takes half a microsecond. |
| [The Metal passes that remain, and two ways to save more of them, 22 December 2026](PASS_LIMITS_MEASUREMENT_2026-12-22.md) | Folding the passes that only clear into the pass that draws saves nine passes and 1.3% of the GPU's time; carrying a pass across command buffers saves less than one a frame, because the next command buffer begins with a barrier that lets shaders sample the target. Neither is adopted: the passes that remain are the game's own order. |
| [The main thread's translated code, and a store in every block, 22 December 2026](JIT_INTERRUPT_CHECK_MEASUREMENT_2026-12-22.md) | A profile of the main thread in a match: 71% the game's own translated modules, none above a fifth, a tenth the kernel waking and waiting for job threads. The macOS port of FEXCore had every translated block store to a page nothing in this host protects, twice at an entry point; left out, a frame costs 2.4% less processor time. |
| [A frame committed to Metal in parts, and an idle GPU after eighty chained passes, 22 December 2026](COMMAND_BUFFER_PARTS_MEASUREMENT_2026-12-22.md) | At the owner's settings the GPU sat idle 0.64 ms in every frame, before the eightieth render pass in a row, and had nothing of a frame until the submit that encodes it ended, 4.7 ms after it began. A probe outside the game shows the driver's limit; committing the frame in three parts removes both: 19% more frames, the same picture, the lowest settings unchanged. Encoding ahead of the submit did not help. |
| [The processor count, the wake count, the compositor, the scene target, and FEXCore's options, 22 December 2026](PROCESSOR_COUNT_MEASUREMENT_2026-12-22.md) | Five places asked for more frames, and none has any: the guest told of four, five, six, or ten processors makes fewer frames than with the eight performance cores; waking exactly the waiters a `futex` wake asks for changes nothing; the compositor takes no GPU time from a window that covers the display; loading and storing the multisampled scene target is 22 µs a pass; FEXCore's untried options give nothing. |
| [The long frames of a match, and shaders converted again in every run, 22 December 2026](SHADER_CONVERSION_CACHE_MEASUREMENT_2026-12-22.md) | A match of two minutes with nine bots has 40 to 51 frames of 20 ms or more: most in the game's own code, 11 to 13 waiting for pipelines, 2 or 3 in FEXCore's compiler. A pipeline whose shaders Metal's cache holds still costs 5 ms on average and up to 64 ms, because MoltenVK converts its SPIR-V again in every run. Conversions kept in files remove that, and a replay of the record makes the same files. A replay started by `run.sh` had loaded the SDK's MoltenVK. |
| [Translated code kept from one run to the next, 22 December 2026](TRANSLATION_CACHE_MEASUREMENT_2026-12-22.md) | FEXCore's disk cache failed in November because the block that reads the time-stamp counter held an address of the host, and missed a tenth of its blocks because it was told a page at a time. Mended, a second boot of the dedicated server compiles 7 blocks of 57,900, for 0.7 s where the first took 2.7, and each block is the instructions a compilation gives. The client is not measured yet. |
| [The client with its translations kept, and what the compiler's time in a match is, 22 December 2026](TRANSLATION_CACHE_CLIENT_MEASUREMENT_2026-12-22.md) | With the cache the client reaches its map in 15 to 16 s for 18 to 19, and a burst of new blocks in a match costs a third; the files take 332 MB, and the pacing of a match shows no gain. The validation reports three blocks of 135,533, each two translations FEXCore keeps under one key. The two seconds a match spends in the compiler's entry are not compilation: blocks push each other out of a thread's table, and FEXCore's second table removes nine tenths of it for 130 to 180 MB on the dedicated server. The client's translations, 166 MB, do not fit FEXCore's largest code buffer. |
| [FEXCore's second table of blocks and its code buffers on the client, 22 December 2026](CODE_BUFFER_MEASUREMENT_2026-12-22.md) | A second table of blocks for each thread saves five entries to the compiler in six, and a still view presents 2% less with it and takes 390 MB more: it stays off. The client writes 233 MB of code in a match of five minutes and upstream's four buffers, the largest of 128 MB, are nearly full by then. One buffer of 512 MB translates a sixth less and presents 1% less; buffers from 64 MB to 512 MB, still dropped when full, present 2 to 4% more than upstream's in the same series, and that is the patch |
| [The C library on the main thread in a match, 22 December 2026](LIBC_IN_A_MATCH_MEASUREMENT_2026-12-22.md) | A profile of a match by the functions of the rebuilt glibc: slow thread-local access holds 1.2% of the main thread and copies 2.2%, a fix of the first would take back under 1% and long copies are already vector loops, so neither backlog item is taken up |
| [Who waits on whom in a match frame, and the main thread's priority, 22 December 2026](THREAD_PRIORITY_MEASUREMENT_2026-12-22.md) | A round that is being played waits for the main thread, with the GPU at two thirds. The game asks SDL for the normal priority on that thread, which host SDL makes 37 under the 47 of every other guest thread: one wake in five of a pool thread moved the main thread to another processor, 27 times a frame. Answered by the host, the request leaves it in the class: 5 to 7% more frames, 10% more with four performance cores taken. |
| [Route and effort review, 27 November 2026](ROUTE_AND_EFFORT_REVIEW_2026-11-27.md) | Owner-requested assessment of the chosen route, its technical gates, alternative libc strategies, Native VIctory reuse, and realistic effort. |

## Backlog

| Document | Purpose |
| --- | --- |
| [Future work](FUTURE_WORK.md) | Ideas that need a decision record before they enter the plan. |

## Documentation policy

English is the only language for tracked documentation. Code identifiers, commands,
and paths stay in English too.

- Evidence is tagged **CONFIRMED** (measured here or read from a primary source),
  **REPORTED** (secondary source, cited), **INFERRED** (reasoned from confirmed facts),
  or **UNKNOWN**. A claim moves up only with new evidence, recorded with its date.
- Research and probe results are dated in their file name (`NAME_YYYY-MM-DD.md`) and
  are not rewritten later. Newer findings get a new dated document that links back.
- Every document other than this index opens with a `## Status` section.
- Dates are absolute ("26 November 2026"), never relative.
- Paths are neutral: `~`, `$HOME`, `<game_dir>`. Never a real home directory.
- Nothing derived from Valve's binaries is recorded beyond counts, public interface
  names, and the option and configuration key names needed to describe behavior, as
  the [policy](ANTI_CHEAT_AND_INTEGRITY_POLICY.md) explains.
- No credential, token, Steam session file, or machine-specific report belongs here.

## Checks

```bash
tools/check.sh
```

Run from the repository root, the check suite includes the documentation checker
(`docs/tools/check_docs.py`) and its tests. The project uses no Git hooks, so run it
before every commit. The checker rejects non-English prose, broken relative
links, home paths, likely secrets, missing status sections, and invalid dates in file
names.
