# Decision: record the game's pipelines and compile them before a match

## Status

Accepted on 30 November 2026 by the project owner, after a casual match ended
in a connection error that the [measurement of the same
day](SHADER_CACHE_MEASUREMENT_2026-11-30.md) traced to shader compiling. The
owner accepted a plan of four layers; this record covers the first three and
the diagnostics. The fourth, not letting a compile hold a frame at all, changes
what is drawn and needs a decision of its own.

## Context

- **A frame waits for every pipeline it uses for the first time.** The
  renderer creates a pipeline when it first needs it, MoltenVK translates its
  shaders and has Metal compile them, and the frame goes on when they are
  done. Metal's compiler made one library at a time for the game: about a
  second of compiling for each second of a first match on a map.
  (CONFIRMED)
- **Two caches spare it, and both can be lost.** The game's own pipeline cache
  is dropped whenever the driver's pipeline cache UUID changes, which the move
  to a MoltenVK built from source did. Metal's cache, kept per bundle
  identifier, belongs to one compiler and one GPU version, and macOS may empty
  it. (CONFIRMED)
- **Online, a long enough frame loses the match.** The owner's first casual
  after the driver change had a frame of 28.6 s and was dropped by the server
  for timing out. (CONFIRMED)
- **Steam solves this on Linux with Fossilize**, Valve's recorder and replayer
  of Vulkan pipelines under the MIT licence: a layer records what a game
  creates, and Steam replays the records before the game starts. Steam also
  hands out records gathered from other players; nothing like that exists for
  this project, and the records hold the game's shaders, which the project
  may not distribute. (CONFIRMED)
- **Replaying works here.** A replay from inside the host's bundle filled
  Metal's cache so that a following first match compiled 2.6 s instead of
  about 55 s; what remained was what no earlier session had recorded.
  (CONFIRMED, [measurement](SHADER_CACHE_MEASUREMENT_2026-11-30.md))

## Decision

1. **Fossilize at a pinned commit.** `tools/fossilize-build.sh` builds its
   capture layer and its replay and merge tools from commit `556da9ff`, for
   arm64 and x86-64, with the patches in `tools/fossilize/`:
   - the replayer asks the Vulkan loader for portability drivers, without
     which macOS's loader hides MoltenVK from it;
   - the Linux-only launcher of replayer processes is left out on macOS, where
     Fossilize replays in one process;
   - `--trust-recorded` skips Fossilize's feature filter, which is made for
     records gathered on other devices and refuses most of the game's
     pipelines here, for a record made on this device;
   - `--report-progress` writes one line per pipeline, for a progress bar.
2. **Every session records.** When the launcher names the layer's directory
   (`CS2METAL_PIPELINE_LAYER`) and the record's (`CS2METAL_PIPELINE_CACHE`), the
   host has its Vulkan loader run the capture layer. The record lives in
   `~/cs2-metal/data/pipelines`. A session writes only what the record lacks,
   in a part of its own; after the game ends the launcher merges the parts
   into the record.
3. **The record is replayed whenever Metal's cache cannot be trusted.** A stamp
   kept beside the record names what the last replay was made for: the
   driver library (by its SHA-256), the macOS build, the bundle identifier, and
   Metal's cache directories for it. When the current state differs, or the
   cache directory is gone, the launcher replays the whole record, from inside
   the host's bundle, with its progress on screen ("Preparing shaders"). It
   starts on its own after an update of the app or of macOS. It can be skipped;
   an online start while the record is not replayed asks first.
   The replayer opens the Vulkan loader by name and is shown its directory as
   dyld's fallback path, so that the driver is the one the manifest names.
   Until 22 December 2026 the directory was given as `DYLD_LIBRARY_PATH`,
   which dyld tries before a library's own path: started by `run.sh`, where
   the loader is the Vulkan SDK's, the replay loaded the MoltenVK that sits
   beside it in the SDK, release 1.4.2, in place of the pinned driver, and
   filled Metal's cache with what that one writes. The app, whose loader sits
   beside the pinned driver, was not affected. (CONFIRMED by the libraries
   dyld lists for a replay, before and after)
4. **A first record is offered.** The app's settings offer to record it, by
   the owner's choice of 1 December 2026 there only: the game starts offline
   (`-insecure`) without the Steam overlay and in the background
   (`CS2METAL_BACKGROUND=1`): not brought forward, without the focus (so
   muted by the game itself), in a 640 by 360 window behind the others, with
   App Nap held off; the owner's video settings are not changed. The game
   then renders at the window's size with the same formats and multisampling,
   and the pipelines are the same: on de_mirage a foreground tour right after
   a background one found 2 pipelines the background one had not, of about
   330. The app
   takes it to each bomb and hostage map installed, with bots, through the
   engine's remote console on the loopback interface (`-netconport`), and
   quits it. On each map the player joins a team, is given and fires five
   weapons and throws each kind of grenade (smoke, flash, high explosive,
   molotov, incendiary, decoy), with cheats on for that offline session only,
   and stays while the smoke and fire burn. A tour of three maps without the
   weapons took two minutes on an M1 Max and recorded 478 graphics pipelines;
   the weapons and grenades added 63 more on de_dust2, in 86 s for the map.
   These commands are sent only in the tour's offline session; nothing is
   ever sent to a game that plays online.
5. **Nothing recorded leaves the Mac.** The record holds the game's shaders.
   It is never tracked, never put in a release, and never sent anywhere.
6. **Releases carry Fossilize** (the layer, `fossilize-replay`, and
   `fossilize-merge-db`) with its licence, built by the release workflow from
   the pinned commit.

## Consequences

- A first match after a driver or macOS change compiles seconds, not a minute,
  for what earlier sessions reached. Pipelines no session reached still
  compile in the match that first reaches them.
- An update of the app is covered too. With a locally packaged app whose host
  and replayer had never run, the replay compiled 338 libraries in about
  90 s once, then nothing; the new host's first offline match on de_inferno,
  with the game's own cache dropped, created 546 pipelines and compiled 10
  times, 1.1 s in all, the longest frame 103 ms (1 December 2026).
- The stamp names the driver library by its bytes, so a release whose
  MoltenVK was built again from the same commit replays the record once; when
  Metal's cache holds everything that takes seconds.
- The record takes room: 74 MB after one session on one map, nearly all of it
  the game's shader modules, which the renderer creates all at once. Later
  sessions add only new pipelines.
- A replay of a full record takes minutes of compiling on every core, after
  each change of driver or macOS.
- A third-party piece more in the app, in the host's process while it plays:
  the capture layer sits between the host's Vulkan loader and the driver. It
  reads what the game hands the driver and writes the record; it changes
  nothing of the guest and nothing the driver sees.
- A build from a checkout needs Fossilize built once (`build.sh` does it).
