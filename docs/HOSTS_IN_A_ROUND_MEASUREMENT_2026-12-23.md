# The Rosetta host against the native host in a round, 23 December 2026

## Status

Measured in the night of 23 December 2026 on the owner's Apple M1 Max, eight
performance cores and two efficiency cores, macOS 27.2, on a display of 2560 by
1440 at 165 Hz, with both hosts built from the checkout at commit `1eff6a8`:
the x86-64 host under Rosetta 2, and the arm64 host with FEXCore at commit
`1c4f04b7` and its patches, without the entitlement that gives it the
processor's memory order. Both used MoltenVK at commit `5189f8de` with the
patches of `tools/moltenvk/` at level 9, built for both architectures. Every
boot was offline, with `-insecure`, under the authorization in `AGENTS.md`, at
the owner's video settings, with the screen unlocked. The hosts were last
compared on [28 November](NATIVE_SECOND_MEASUREMENT_2026-11-28.md), in a match
of moving bots, and found level within the scatter. Not edited after the fact.

## Questions

1. Which host presents more frames in the scenes the driver and the threads
   were measured in this month?
2. Where does each spend a frame?

## Method

- **The scenes.** Those of
  [the measurement of the main thread's waits](THREAD_PRIORITY_MEASUREMENT_2026-12-22.md):
  `+map de_dust2`, nine bots that stand still, at the owner's settings. The
  round: the player alive at a fixed place, the round running. The freeze time:
  the same player before the round. The spectator: no player, in the freeze
  time.
- **The frames.** Presents in each of the last three ten-second periods of a
  boot, the last two for the spectator and the freeze time, with the median of
  the time between two (`CS2METAL_VULKAN_TRACE`). In a round the median is a
  frame that holds a tick of the game's server.
- **The threads and the GPU.** Each thread's share of a processor over ten
  seconds (`CS2METAL_THREAD_TRACE`) and the GPU's utilization from the I/O
  registry.
- **The order.** Boots alternate: native, Rosetta, Rosetta, native, native,
  Rosetta in the round; Rosetta, native, native, Rosetta as a spectator; one
  pair in the freeze time.
- **The Rosetta host's bundle** had an identifier of its own, so that Metal's
  shader cache of neither installed host was touched. Its first boot compiled
  shaders with frames of up to 7.8 s and is not counted.

## Results

| Scene | Host | Presents in ten seconds | Median frame | Main thread | Render thread | GPU |
| --- | --- | --- | --- | --- | --- | --- |
| Round | Native | 1,072, 1,064, 1,086 | 11.5 to 11.6 ms | 81% | 37% | 74% |
| Round | Rosetta | 1,166, 1,170, 1,176 | 10.0 to 10.1 ms | 76% | 66% | 79% |
| Round | Rosetta | 1,155, 1,141, 1,159 | 10.1 to 10.2 ms | 76% | 65% | 78% |
| Round | Native | 1,059, 1,094, 1,081 | 11.7 to 12.0 ms | 80% | 36% | 74% |
| Round | Native | 1,070, 1,088, 1,081 | 11.5 to 11.7 ms | 80% | 35% | 75% |
| Round | Rosetta | 1,188, 1,194, 1,197 | 9.7 to 9.8 ms | 75% | 67% | 83% |
| Spectator | Rosetta | 847, 835 | 11.8 to 11.9 ms | 60% | 80% | 99% |
| Spectator | Native | 833, 834 | 12.0 ms | 70% | 44% | 99% |
| Spectator | Native | 838, 837 | 12.0 ms | 69% | 44% | 99% |
| Spectator | Rosetta | 838, 838 | 11.9 ms | 60% | 79% | 99% |
| Freeze time | Rosetta | 1,025, 1,034 | 10.1 to 10.2 ms | 71% | 80% | 97% |
| Freeze time | Native | 989, 1,000 | 12.0 to 12.2 ms | 79% | 48% | 97% |

- **In a round the Rosetta host presents 9% more frames**: 1,172 against 1,077
  on average, every period of every Rosetta boot above every period of every
  native one, and a frame with a tick takes 10.0 ms where it takes 11.7.
  (CONFIRMED, three pairs)
- **As a spectator the two are level**: the GPU is the limit, at 99%.
  (CONFIRMED, two pairs)
- **In the freeze time the Rosetta host presents 3% more.** (one pair)
- **The main thread costs less under Rosetta and the render thread more.** In
  a round the main thread takes about 6.5 ms of a processor a frame under
  Rosetta and 7.5 ms natively, and the render thread 5.6 ms and 3.3 ms.
  (computed from the shares and the counts above)

## Interpretation

- The main thread's work of a frame takes about 13% less processor time
  translated by Rosetta than by FEXCore without the processor's memory order,
  which is the size of what that order gave FEXCore in
  [its measurement](HARDWARE_TSO_MEASUREMENT_2026-12-02.md), 13 to 18%. Rosetta
  has it. (INFERRED: the two were not measured side by side)
- The driver runs natively in the arm64 host and translated in the Rosetta
  host, and a Vulkan call that crosses the bridge there switches the thread's
  segment base twice: the render thread pays 70% more a frame. Where the GPU and the driver's
  passes limit the frame, that is what the Rosetta host loses again.
- A round is the main thread's, so the Rosetta host is ahead there, and it is
  the scene a player spends a match in. `run.sh` of a checkout starts the
  Rosetta host; the app carries the native host only, by the owner's
  [decision](NATIVE_APP_DECISION.md), which this measurement does not change.
- Each host has one thing left to take from the other: the native host the
  processor's memory order, which needs an entitlement of a paid developer
  account, and the Rosetta host a driver that runs natively
  ([study](NATIVE_VULKAN_PROCESS_STUDY_2026-11-27.md)).

## Open

- A match against people, where the main thread has more to do than in a round
  of nine bots that stand still: the owner's to measure.
- The native host with the entitlement, beside the Rosetta host.
- A Mac with four performance cores.
- Whether the Rosetta host's render thread, at two thirds of a processor in a
  round and four fifths outside one, is what limits its frame.
