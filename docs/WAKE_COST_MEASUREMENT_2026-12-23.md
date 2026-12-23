# What takes a wake's latency off a frame: a look before parking, a realtime pool, Game Mode, the cores' frequency, 23 December 2026

## Status

Measured in the night of 23 December 2026 on the owner's Apple M1 Max, eight
performance cores and two efficiency cores, macOS 27.2, on a display of 2560 by
1440 at 165 Hz, with the native arm64 host built from the checkout at commit
`e84c16b`, FEXCore at commit `1c4f04b7` with its patches, and MoltenVK at commit
`5189f8de` with the patches of `tools/moltenvk/` at level 9. The changes
measured were in hosts built for the tests and are not in the tree. Every boot
was offline, with `-insecure`, under the authorization in `AGENTS.md`, at the
owner's video settings. It follows
[the measurement of the main thread's waits](THREAD_PRIORITY_MEASUREMENT_2026-12-22.md),
which left three questions open: whether a thread that spins a little before
it parks takes the wake's latency off the frame, why busy neighbours help, and
whether anything a program may ask of macOS gives the same without spinning.
Not edited after the fact.

## Questions

1. What does a look of 30 µs before every wait give a round, and what does it
   cost?
2. Does a pool of realtime threads run sooner after its wake?
3. Is Game Mode on while the game runs?
4. What does the kernel do when a thread is woken onto an idle core?
5. Do the performance cores run below their highest frequency in a round?

## Method

- **The scene.** The round of the measurement before: `+map de_dust2`, nine
  bots that stand still, the player alive at a fixed place of the CT spawn,
  the round running, at the owner's settings.
- **The frames.** Presents in each ten-second period, with the median of the
  time between two (`CS2METAL_VULKAN_TRACE`). The frames of this scene come in
  two lengths, and the median is one of the longer: a frame that holds a tick
  of the game's server, by the measurement before.
- **Alternation inside a boot.** Boots of one setting differ by more than the
  settings do: four boots without the look presented 746 to 1,124 frames in a
  period and four with it 887 to 1,153. The test hosts therefore changed the
  setting each time the pacing was reported, and the periods of one boot
  alternate between the two.
- **The look.** A futex wait read its word for up to 30 µs before it parked and
  answered `EAGAIN` if the word changed, as Linux does for a wait that comes
  late; `epoll_wait` scanned its descriptors for as long. On every thread.
- **The realtime pool.** The seven threads of the game's pool took
  `THREAD_TIME_CONSTRAINT_POLICY` with a computation of 500 µs and a constraint
  of 1 ms, which is priority 97, and in the other periods went back to a
  timeshare thread. macOS refused them the user-interactive class again
  (`pthread_set_qos_class_self_np` answered `EPERM`), so the other periods ran
  the pool at priority 31, under the main thread's 47, and not at 47.
- **Game Mode.** `gamepolicyctl game-mode status`, a tool of Xcode, every eight
  seconds through a boot, with the screen unlocked.
- **The frequency.** A program built for the test read the time each core and
  each cluster spent in each of its performance states, every ten seconds
  through a boot, from the channels of the group `CPU Stats` that macOS's
  IOReport library gives a program without root, and the frequency of each
  state from the I/O registry. The library is not a public interface.
- **The kernel.** Apple's published source of XNU at the tag
  `xnu-12377.121.6`: `osfmk/kern/sched_clutch.c`, `osfmk/kern/sched_prim.c`,
  `osfmk/kern/thread_group.c`, `osfmk/arm64/machine_routines.c`. Whether the
  kernel of macOS 27.2 is that source is not known.

## Results

### A look before parking

One boot, the periods of the scene in order:

| Look | Presents in ten seconds | Median frame |
| --- | --- | --- |
| 30 µs | 1,027, 1,056, 1,040, 1,043, 1,039, 1,034, 1,016 | 11.7 to 12.0 ms |
| None | 1,028, 1,008, 1,022, 1,021, 1,016, 1,013 | 12.0 to 12.1 ms |

- **1.8% more frames**: 1,036 against 1,018 on average, and each period with
  the look but the first above the periods beside it. (CONFIRMED, thirteen
  periods of one boot)
- **For half a processor more.** In a pair of boots the main thread takes 86%
  of a processor with the look and 79% without, the render thread 40% and 34%,
  and each of the seven pool threads 33% and 27%: 3.57 processors against
  3.02, 18% more. (one pair)
- The 99th percentile of a frame is the same, 13.4 to 13.9 ms, with 14.3 ms
  in one period with the look.
- A look of 100 µs presented 5% more for 1.2 processors more in the one boot
  of the measurement before.

### A realtime pool

One boot, the periods of the scene in order:

| The pool's threads | Presents in ten seconds | Median frame |
| --- | --- | --- |
| Realtime, priority 97 | 1,083, 1,090, 1,087, 1,084, 1,088, 1,082, 1,084 | 11.9 to 12.0 ms |
| Timeshare, priority 31 | 1,091, 1,085, 1,081, 1,092, 1,090, 1,083 | 11.5 to 11.6 ms |

- **The same frames**: 1,085 against 1,087. (CONFIRMED, thirteen periods of
  one boot; the thread trace shows 97 and 31 in turn)
- **A frame with a tick is 0.3 to 0.4 ms shorter with the pool under the main
  thread** than with it above, and as the count is the same, the frames
  without a tick are longer by as much. (the medians CONFIRMED, the rest
  INFERRED)
- A boot with the pool realtime from start to end ran and quit as any other:
  1,066, 1,088 and 1,091 presents.

### Game Mode

- **On.** The first reading, 8 s after the start, says on, and so does every
  one until the game quits, eleven readings; the three after say off.
  (CONFIRMED, one boot with the screen unlocked)

### The cores' frequency

Three samples of ten seconds in the round, one boot:

| | State asked for | State the cluster ran in |
| --- | --- | --- |
| First cluster of four performance cores | The highest, 3,228 MHz, all the time | 3,036 MHz for 77 to 78% of the time, 3,132 MHz for 14 to 17%, 3,168 MHz for 6 to 9% |
| Second cluster of four | The highest, all the time | 3,036 MHz for 61 to 65%, 3,132 MHz for 10 to 19%, 3,168 MHz for 20 to 25% |
| The two efficiency cores | The highest, 2,064 MHz, all the time | The same |

- **Every core is asked for its highest frequency whenever it runs.**
  (CONFIRMED, three samples)
- **The clusters run 2 to 6% under it**, never at 3,228 MHz, as a cluster does
  with three or four of its cores awake. (the states CONFIRMED, the reason
  INFERRED)
- **Each performance core is idle 13 to 35% of the time**, and the game's nine
  busy threads are spread over all eight. (CONFIRMED, one sample)

### The kernel's source

- **A thread woken onto an idle performance core is signalled at once.** The
  rule for a Mac with two kinds of cores (`sched_edge_ipi_policy`) answers an
  immediate interrupt for a thread below the realtime priorities whose target
  is a performance core, by a setting that is on unless a development kernel
  turns it off. (CONFIRMED in the source)
- **The deferred interrupt, 64 µs by default, is for an idle core of another
  kind** than the one the thread's group is recommended, and a realtime thread
  never gets one. (CONFIRMED in the source)
- **Nothing a program sets enters the choice**: not the class, not the latency
  tier, which the source says affects timers only, not fixed priority, not a
  thread group's flags. The flag for Game Mode needs an entitlement of Apple's
  and is passed to the performance controller, whose source is not published.
  (CONFIRMED in the source)

## Interpretation

- The 24 to 38 µs between a wake and the woken thread running, 23 times a
  frame, are not an interrupt the kernel holds back, and a realtime pool does
  not shorten them. What is left is the core leaving its idle state. (INFERRED
  from the source and from the realtime pool changing nothing)
- Only a thread that does not sleep avoids it, and that is paid in processors:
  half of one for 1.8%, 1.2 for 5%, and four taken by neighbours for 6 to 10%
  in the measurement before.
- **The look is not adopted.** It buys a frame in fifty for a sixth more
  processor time, on a Mac with cores to spare; on a Mac with four performance
  cores the looking threads would take them from the game's nine busy ones.
  (the last UNVERIFIED)
- Game Mode is not what the busy neighbours make up for: it is on. Nor is the
  frequency: the cores are asked for the highest already, and neighbours that
  keep more cores awake can only lower what a cluster reaches. Busy neighbours
  help because they leave the game fewer cores, which then sleep less.
  (INFERRED)

## Open

- A look only where the next work is tens of microseconds away, which would
  cost a small part of what a look on every wait does. Which waits those are
  was not measured.
- Whether a cluster with fewer cores awake reaches 3,228 MHz and runs the main
  thread faster, and whether anything keeps the pool off the main thread's
  cluster: macOS on Apple Silicon takes no thread affinity.
- The realtime pool against a pool at the main thread's priority, which macOS
  would not give back in the test.
- A Mac with four performance cores.
