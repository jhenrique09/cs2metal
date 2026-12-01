# Measurement: the shader caches and a first match, 30 November 2026

## Status

Measured on 30 November 2026 on the owner's Apple M1 Max, macOS 27.2.1, the
game build of that day, with app 0.1.5's MoltenVK and Vulkan loader and the
owner's video settings. Every boot was offline, with `-insecure`, under the
authorization in `AGENTS.md`. It is the evidence of the
[decision](SHADER_CACHE_DECISION.md) to record the game's pipelines and
compile them before a match. Not edited after the fact.

## Why

On 30 November 2026 the owner's first casual match after installing app 0.1.5
ended in a connection error. The game's console log of that session shows no
network trouble (ping 41 to 42 ms, 2 ms of jitter, 0.2% of packets
misdelivered) but one frame of 28.6 s, during which the server dropped the
client for timing out. The unified log of the same minute holds 591 Metal
shader compilations for the game's process, about 75 s of compiling in 65 s,
from the moment the map was loaded. The session was the first with the
MoltenVK the app carries: the game had discarded its own pipeline cache as made
by another driver at start.

This measurement asks what each of the two caches does, and whether the
pipelines can be compiled before a match, without the game.

## The two caches

1. **The game's pipeline cache**, `shadercache/vulkan/shaders.cache.blob` in
   the game's overlay directory. MoltenVK keeps in it the Metal shading
   language it translated from each shader's SPIR-V. The game drops it when
   the driver's pipeline cache UUID changes, as it did with the app's driver.
2. **Metal's shader cache**, under the user's cache directory, in a directory
   named after the bundle identifier of the program that compiles
   (`local.cs2metal.native` for the native host), with one subdirectory per
   compiler and GPU version. It holds what Metal's compiler made of the
   shading language. Compiling the shading language into a library is the
   expensive step: 48 of the 59 s of compiling in a cold boot below.

## Method

Boots of the native host, offline (`-insecure`), with the app's MoltenVK and
Vulkan loader, into `de_inferno` with bots; joined a team, stayed 45 to 60 s,
quit through the engine's remote console. For each boot, the unified log's
Metal compiler entries for the game's process were counted, before and after
the game reached its in-game state, and the game's own reports of frames over
100 ms were read from its console log. Each cache was moved aside for a boot
and put back after it. The scripts are local (`runs/shadercache-boot.sh`).

## Results

| Boot | Game's cache | Metal's cache | Compiles in game | Compiling | Longest frame the game reported |
| --- | --- | --- | ---: | ---: | ---: |
| warm | kept | kept | 39 | 3.9 s | under 100 ms |
| game's cache only dropped | dropped | kept | 0 | 0 s | 113 ms |
| cold, first | dropped | emptied | 624 | 57.5 s | 1,318 ms |
| cold, second | dropped | emptied | 559 | 49.3 s | (none reported; presents 3.5 to 4.7 s apart) |
| replayed, 64 of 300 pipelines | dropped | emptied, then replayed | 434 | 44.0 s | |
| replayed, all 313 | dropped | emptied, then replayed | 197 | 16.3 s | 3,418 ms |
| replayed, all 313, recording | dropped | emptied, then replayed | 65 | 2.6 s | 700 ms |

- **Metal's cache is keyed by what is compiled.** With the game's own cache
  dropped, as after a driver change, a warm Metal cache answered every
  compilation: none reached the compiler. (CONFIRMED)
- **A replay fills it for the game.** Fossilize's replayer, run from inside the
  host's bundle so that Metal files its work under the same identifier, made
  the 313 pipelines (300 graphics, 13 compute) recorded in one earlier session
  in 50 to 51 s on eight threads, 403 s of compiling. The game that followed
  compiled 65 times instead of about 600, for 2.6 s instead of 49 to 58 s.
  (CONFIRMED)
- **What is left is what was not recorded.** That session recorded 24 new
  pipelines, which match the 22 libraries still compiled. The 197 of the
  boot before it, which did not record, are the same in a larger share: each
  match with bots reaches pipelines the one before did not. (CONFIRMED for the
  recording boot; INFERRED for the other)
- **About 160 small compilations happen in every boot with an empty Metal
  cache**, under a second in all, of kinds the game's pipelines do not make
  (CONFIRMED). A replay does not make them and need not (INFERRED: they cost
  under a second).
- **Fossilize's feature filter refused 236 of the 300 graphics pipelines**:
  four of the game's descriptor set layouts exceed what it believes the device
  supports, and every pipeline built on them is dropped. The device created
  them all for the game. The replayer was given an option to skip the filter
  for a database recorded on the same device. (CONFIRMED)
- **The capture layer changes nothing the driver sees.** It only adds a feature
  to the device in a quality-assurance mode the project does not use, and a
  boot that recorded found every replayed pipeline in Metal's cache. (CONFIRMED
  from its source at the pinned commit and from the recording boot)
- **A program never seen by Metal compiles the game's pipeline cache again.**
  The first boot of the checkout's host made 478 compilations, 115 s, before
  the map loaded; the second, none. The app's host, at its installed path,
  made none. (CONFIRMED) Why the first boot of a program misses entries
  another program of the same bundle made is not known.

## What it means

Recording every pipeline the game makes and replaying the record before a match
whenever Metal's cache cannot be trusted (another driver, another macOS,
another compiler, an emptied cache) brings a first match after a driver change
from about a minute of compiling to a few seconds, the few seconds being
pipelines no earlier session reached. Those remain the case the replay cannot
cover. See the [decision](SHADER_CACHE_DECISION.md).
