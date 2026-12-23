# Who waits on whom in a match frame, and the main thread's priority, 22 December 2026

## Status

Measured in the evening of 22 December 2026 on the owner's Apple M1 Max, eight
performance cores and two efficiency cores, macOS 27.2, on a display of 2560 by
1440 at 165 Hz, with the native arm64 host built from the checkout at commit
`925781b`, FEXCore at commit `1c4f04b7` with the macOS port's patch and the
patches of `native/fex/`, and MoltenVK at commit `5189f8de` with the patches of
`tools/moltenvk/` at level 8 and, in a driver built for the tests, a Metal
command buffer committed every 32 render passes. Every boot was offline, with
`-insecure`, under the authorization in `AGENTS.md`, at the owner's video
settings, which were put back afterwards. The Mac was not idle: macOS's own
indexing, a backup program, and at times a compiler ran beside the game, and
boots an hour apart differ by more than the change measured. Every comparison
is therefore of boots that alternate. It follows
[the measurement of the C library](LIBC_IN_A_MATCH_MEASUREMENT_2026-12-22.md),
which left the main thread's waits in a match unmeasured. Not edited after the
fact.

## Questions

1. In a round that is being played, what does a frame wait for: the GPU, the
   render thread, or the main thread?
2. What is the main thread's time made of when it is not running the game's
   code?
3. Is any of it the host's doing?

## Method

- **The scene.** `+map de_dust2`, nine bots that stand still (`bot_stop 1`),
  the player alive at a fixed place and direction of the CT spawn (`setpos`,
  `setang`), three bots in view, the round running with no freeze time,
  `+fps_max 0`, a window of 2560 by 1440 at the owner's settings (1920 by 1080,
  MSAA 2x). The round's interface is the one a player sees most of a match:
  about 113 Metal passes and 950 to 990 draws a present, where the freeze
  time's interface takes about 200 passes and a spectator's 290.
- **The frames.** Presents in each ten-second period, with the median and the
  99th percentile of the time between two (`CS2METAL_VULKAN_TRACE=pacing`). The
  figure for a boot is its last period of 35 seconds in the scene.
- **The threads.** Each thread's share of a processor (`CS2METAL_THREAD_TRACE`)
  and the GPU's utilization from the I/O registry.
- **The waits.** A host built for the test, not in the tree, timed every system
  call and every host call on every thread, summed them by thread and by futex
  word, kept for each word the thread that wakes it, and asked macOS for the
  processor's number before and after each system call
  (`pthread_cpu_number_np`).
- **The priorities.** The same host read each thread's base and scheduled
  priority from the kernel (`thread_info`, `THREAD_EXTENDED_INFO`) two hundred
  times in ten seconds, and wrote a line for each call of
  `SDL_SetCurrentThreadPriority`.
- **A wake alone.** A native program in which one thread that spins wakes seven
  parked ones, one at a time, 20,000 rounds.
- **Fewer cores.** A native program of spinning threads of the user-interactive
  class, run beside the game.
- **Game Mode.** On during a boot of the scene, as macOS decides it
  (`gamepolicyctl game-mode status`, asked four times in the boot).

## Results

### What a frame waits for

At 89 to 91 presents a second, before any change:

| Thread | Share of a processor |
| --- | --- |
| The main thread | 79 to 82% |
| `VKRenderThread`, the busiest | 32 to 33% |
| `GlobPool`, each of seven | 25% |
| All threads | 3.2 to 3.4 processors |

- **The GPU does not limit this scene.** Its utilization is 60 to 68%, and its
  work is 6.7 to 7.5 ms of a frame of 11.2 ms on average. (CONFIRMED)
- **The render thread does not either.** Of ten seconds it waits 6.2 for the
  main thread and the pool to give it work and spends 2.1 inside
  `vkQueueSubmit`, where MoltenVK encodes the frame. (CONFIRMED)
- **The frame waits for the main thread**, which is never idle for want of
  something to do: what it does not spend running is spent on the pool.
  (CONFIRMED)

### The main thread's time outside the game's code

Over ten seconds and 889 presents:

| What | Calls | Time | A frame |
| --- | --- | --- | --- |
| `epoll_wait`, waiting for a pool thread to finish | 5,236 to 5,492 | 718 to 727 ms | 0.81 ms |
| `futex` wakes that found a waiter | 70,448 to 73,070 | 505 to 544 ms | 0.57 to 0.61 ms |
| `futex` waits on a word the pool wakes | 8,014 to 8,732 | 288 to 379 ms | 0.32 to 0.43 ms |
| The pump of the window's events | 889 to 918 | 41 to 43 ms | 0.05 ms |

- **A wake costs the main thread 7.2 to 7.4 µs on average, and a pool thread
  1.9 µs** for the same call on another word. Four wakes in five of the main
  thread's take under 10 µs; the rest take 10 µs to a millisecond. (CONFIRMED)
- **Natively the call takes 1.2 µs** at the median and 1.5 µs on average, with
  a waiter parked; a Mach semaphore, a dispatch semaphore, and a condition
  variable cost the same. The woken thread runs 24 to 38 µs after the call.
  (CONFIRMED)
- **One wake in five of the main thread's ends on another processor**: 14,043
  to 14,505 in ten seconds, which took 434 to 487 ms together, 31 to 34 µs each. The main thread came back from a system call on another processor
  24,062 to 24,232 times, 27 a frame, and made 4.3 to 4.4% of its system
  calls on an efficiency core. (CONFIRMED)

### The priorities

| Thread | Base priority |
| --- | --- |
| The main thread | 37 |
| `VKRenderThread`, the busiest | 45 |
| `GlobPool`, each of seven, and the other three render threads | 47 |


- **The host gives every guest thread the user-interactive class**, which is
  47 for a game in front. (CONFIRMED)
- **The game asks SDL for a priority on six threads**: normal on its main
  thread, high on its render thread, time critical on its mixer and three
  others. (CONFIRMED)
- **Host SDL makes normal 37 and high 45 on macOS** (`pthread_setschedparam`,
  which also takes the thread out of the classes). (CONFIRMED: the priorities
  read, and SDL's source)
- So the thread every frame waits on ran below the threads it wakes. A pool
  thread woken on the main thread's processor takes it at once, and the main
  thread goes on when another processor picks it up. On Linux the same calls
  leave the main thread where the pool is: normal is what every thread starts
  with.

### The change

`SDL_SetCurrentThreadPriority` is answered by the host for normal and high:
the thread stays in the user-interactive class, and host SDL is not asked. Low
and time critical go to host SDL as before.

With it, over ten seconds and 1,071 to 1,076 presents:

| What | Before | After |
| --- | --- | --- |
| The main thread's base priority | 37 | 47 |
| A wake that found a waiter, on average | 7.2 to 7.4 µs | 1.27 µs |
| Wakes that ended on another processor | 14,043 to 14,505 | 89 |
| System calls on an efficiency core | 4.3 to 4.4% | 1.3% |
| `epoll_wait` | 718 to 727 ms | 1,214 ms |
| `futex` waits on the pool's word | 288 to 379 ms | 464 ms |

The main thread now waits for the pool where before it was off its processor
while the pool worked.

Presents in ten seconds, boots alternating:

| Pair | Before | After |
| --- | --- | --- |
| First, a host that chooses by a variable | 1,008 | 1,106 |
| Second | 1,030 | 1,048 |
| Third | 1,013 | 1,104 |
| Fourth, the host of the commit against the one before it | 1,044 | 1,124 |
| Fifth | 1,047 | 1,065 |
| Sixth | 1,028 | 1,086 |

- **5 to 7% more frames**: 1,017 to 1,086 on average in the first three pairs
  and 1,040 to 1,092 in the last three. The median frame goes from 12.1 to
  12.3 ms to 11.4 to 11.9 ms, and the 99th percentile from 13.5 to 13.8 ms to
  12.8 to 13.3 ms in five boots of the six, with 16.6 ms in the sixth, which
  had three long frames. (six pairs)
- **10% more with four performance cores taken**: beside four spinning threads
  of the same class, 1,042 and 1,054 presents before, 1,156 and 1,162 after.
  A Mac with four performance cores has that many for the game's nine busy
  threads. (two pairs, on this Mac; no such Mac was measured)

### A pool below the main thread

With the change, one boot each, beside boots without a variant at 1,052 to
1,106 presents in ten seconds:

| Variant | Presents in ten seconds |
| --- | --- |
| The threads `clone` makes one priority below the main thread | 1,093 to 1,098 |
| The same, three below | 1,039 to 1,084 |

The same class is enough: a pool below the main thread adds nothing.

### Busy neighbours

With the change, beside spinning threads that have nothing to do with the game:

| Spinning threads | Presents in ten seconds |
| --- | --- |
| None | 1,087 to 1,091 |
| One | 1,111 to 1,120 |
| Two | 1,096 to 1,135 |
| Four | 1,156 to 1,162 |

The game presents more frames with fewer cores to itself. Either the cores'
frequency follows how busy their cluster is, or the game's threads lose less
by staying on fewer processors; this measurement does not tell which.

## Interpretation

- A frame of a round that is being played is the main thread's: about 9 ms of
  translated game code and 2 ms of waiting for the pool, with the GPU at two
  thirds. What limits a frame of the freeze time or of a spectator is the
  count of Metal passes instead, which is measured apart.
- The one cost that was the host's own doing was the order of the threads'
  priorities, which came from two layers each doing what is right alone: the
  host raising every thread to the class of a game, and SDL's table for macOS
  placing "normal" under that class. It is fixed.
- What is left of the main thread's waits is the game's own design: a pool
  woken and waited on 23 times a frame, at macOS's price for waking a thread,
  1.3 µs for the waker and 24 to 38 µs before the woken thread runs.

## Open

- Whether a thread that spins a little before it parks takes the wake's latency
  off the frame. A first boot with 100 µs on every thread presented 5% more for
  1.2 processors more; it is measured apart.


- Why busy neighbours help, and whether anything a program may ask of macOS
  gives the same without spinning.
- A Mac with four performance cores, where the change should matter most.
- The same scene on the Rosetta host, whose threads take the same path through
  host SDL.
