# What the pauses after a map loads are, 1 December 2026

## Status

Measured on 1 December 2026 on the owner's Apple M1 Max, macOS 27.2, with the
native arm64 host, the owner's driver (MoltenVK `5189f8de` with the patches of
`tools/moltenvk/` at level 2) and pipeline cache, warm. Every boot was offline,
with `-insecure`, under the authorization in `AGENTS.md`. It answers what the
[shader cache measurement](SHADER_CACHE_MEASUREMENT_2026-11-30.md) left open:
with every cache warm, presents still stop for about 1.7 s as a map finishes
loading and 0.7 s as the player joins a team, and they are not shaders. The
method is Recall's (https://github.com/AsherJN/recall, version 1.6.7): read a
process's counters from outside, without suspending it, and take a short stack
sample only where a pause is. Not edited after the fact.

## Questions

1. During each pause, is the game reading the disk, faulting pages in, waiting
   for a processor, or busy on its own?
2. If busy, with what: the game's code, the translator compiling it, Metal?

## Method

- **`tools/process-probe`**, adapted from Recall's probe (Apache License 2.0,
  see its NOTICE): every 25 ms the game's CPU time, time runnable, page faults,
  page-ins and bytes read (`proc_pid_rusage`, `proc_pidinfo`), the host's CPU
  ticks; every 250 ms the processes that used the processors besides the game.
- **The pauses** are the presents the host's pacing trace
  (`CS2METAL_VULKAN_TRACE=pacing`) names as 250 ms or more after the one before;
  the counters are summed over each.
- **Classes**, strongest first: disk reads (20 MB a second or 500 page-ins a
  second), page faults, waiting for a processor (runnable but not running
  250 ms a second with the host busy 90% or more), the process's own work
  (80% of a processor or more).
- **Stacks**: in the third boot, two bounded samples (`sample`, one second at
  10 ms), one as the console reports the player in the map and one 12.3 s
  later, when the script has the player join a team. Each sample's leaves were
  grouped by thread and by kind: waiting, translated game code, the host and
  its translator, Metal.
- **Boots**: three, `de_mirage`, the fixed-view script of
  `docs/GPU_TIME_MEASUREMENT_2026-12-01.md`.

## Results

| Boot | Pauses after loading (ms) | Joining a team (ms) | What else ran on the Mac |
| --- | --- | --- | --- |
| 1 | 284, 1013, 261, 252, 460, 371, 942, 308, 554 | 376 | busy: host 100% in the long pauses |
| 2 | 858, 316, 298, 757, 537 | 374 | another session's Rust build (0.4 to 0.9 of a processor) |
| 3 | 281, 857, 339, 335, 807, 337, 293 | 519 | quiet: other processes 0.3 to 0.6 of a processor |

- **On a quiet Mac the pauses are the game's own work.** In boot 3 every pause
  after the first is the process's own work: 0.9 to 2.4 processors of CPU,
  under 1 MB read, a few thousand page faults, and under 70 ms runnable without
  running but in the two longest (403 and 265 ms). (CONFIRMED)
- **The first pause after loading may read the disk**: 243 MB in boot 1 (and
  130 MB in the second), 9 MB in boot 3, 1 MB in boot 2. (CONFIRMED)
- **On a busy Mac the same pauses wait for processors.** In boot 1 the host was
  busy 100% in the long pauses and the game waited 360 to 980 ms for a
  processor in each; the pauses were longer. (CONFIRMED; what else ran was not
  recorded in that boot)
- **The main thread runs the game's own code and waits for its job threads.**
  Of the main thread's samples in the pause of 807 ms, 25 in translated game
  code, 5 in the host, and 28 waiting, nearly all in the game's own futex waits
  and in `epoll`; in the pause of joining a team, 37 in game code, 7 in the
  host, 12 waiting. (CONFIRMED, two samples)
- **The translator's compiler is not it**: under 1% of all threads' samples
  were in FEX's decoder, its passes, or its code generator. (CONFIRMED, two
  samples)
- **Metal is not on the main thread**: its compiling ran on the four workers of
  the asynchronous pipelines, in the background. (CONFIRMED, two samples)

## Interpretation

- What is left of the pauses is the game doing what it does when a player
  arrives, at the speed the translated code runs, plus a read of assets right
  after loading. Nothing named is within the host's reach: no file is read
  slowly, no page fault storm, no host lock, no compiling on the main thread.
  No change is proposed.
- A busy Mac makes them worse: other programs' work on the processors lands in
  the game's pauses.

## Open

- Whether FEX's code for the game's main thread could be faster is a question
  of the translator's code generation, not measured here.
