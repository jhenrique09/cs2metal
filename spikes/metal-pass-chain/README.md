# Probe: a run of Metal render passes that each depend on the one before

Encodes a run of small render passes, one triangle each to a 64 by 64 target,
takes the GPU's timestamp at the start and the end of every pass's vertex and
fragment stage, and reports where the GPU sat idle between two passes. It
answers why a frame of Counter-Strike 2 at the owner's settings had the GPU
idle for 0.6 ms before its hundredth pass, in every frame
([measurement](../../docs/COMMAND_BUFFER_PARTS_MEASUREMENT_2026-12-22.md)).

    spikes/metal-pass-chain/run.sh

On an Apple M1 Max, macOS 27.2, 22 December 2026, two series of twenty runs of
200 passes each:

| The passes | GPU time of a run | Idle between passes |
| --- | --- | --- |
| A target each | 7.5 and 8.2 ms | none over 0.3 ms |
| Two targets in turn | 7.5 and 8.2 ms | none |
| One target | 8.8 and 9.2 ms | 0.7 to 0.8 ms before pass 80 and before pass 160, every run |
| A target each, one depth texture loaded and stored by all | 8.9 and 10.2 ms | 0.8 ms before pass 80 and before pass 160, every run |
| A target each, each sampling the target of the pass before | 8.9 and 10.3 ms | 0.8 ms before pass 80 and before pass 160, every run |
| One target, a command buffer committed every 8, 20, or 40 passes | 7.5 to 8.1 ms | none |
| One target, committed every 60 passes | 7.6 and 8.4 ms | 0.36 ms before pass 80 in 9 of 20 runs of the second series |
| One target, committed every 70 passes | 8.3 and 9.4 ms | 0.8 ms before pass 80, in 39 of 40 runs |
| One target, committed every 78 passes | 8.8 and 10.2 ms | 0.8 ms before pass 80 and before pass 160, every run |

On 23 December 2026, with `HOLD=1`: the command buffers are enqueued as they
are created and committed when all are encoded, the last first, so that the
GPU has all of them at once.

| The passes | GPU time of a run | Idle between passes |
| --- | --- | --- |
| One target, one command buffer | 8.6 and 9.5 ms | 0.6 to 0.7 ms before pass 80 and before pass 160, every run |
| One target, committed every 20, 32, or 40 passes | 7.6 to 8.2 ms | none |
| One target, every 20, 32, or 40 passes, held and committed together | 7.6 to 8.2 ms | none |

Without the timestamps, 79 passes to one target take the GPU 2.9 and 3.1 ms
and 81 take 3.7 and 4.2 ms; to two targets in turn, 2.9 and 3.4 ms, and 3.0
and 3.5 ms.

What it shows, on this GPU:

- A pass that depends on the pass before it, because it renders to the same
  texture, loads the same depth texture, or samples what that pass rendered,
  extends a chain. The eighty-first pass of a chain starts 0.7 to 0.8 ms after
  the eightieth ends, with the GPU idle in between, and the count begins again.
- Passes that depend only on the pass before the last (two targets in turn) do
  not form a chain, at any length tried.
- The chain is counted across command buffers, but short command buffers
  committed as they are encoded do not stall: every 8, 20, or 40 passes, never;
  every 60, sometimes and for half as long; every 70, as one command buffer
  does.
- Short command buffers do not stall when they reach Metal together either:
  what counts is how many passes a command buffer holds, not that the GPU
  starts on it early
  ([measurement](../../docs/SHORT_COMMAND_BUFFERS_MEASUREMENT_2026-12-23.md)).
- A small pass moves the end of the run by about 40 µs with the GPU otherwise
  idle.

Why the driver does it is not known; the probe only measures it. The limit may
differ on another GPU: `probe` takes the number of passes and of runs as
arguments, and `GAP`, `TARGETS`, `DEPTH`, `CHAIN`, `COMMIT`, `HOLD`, and
`SAMPLED` in the environment, described at the top of `probe.m`.
