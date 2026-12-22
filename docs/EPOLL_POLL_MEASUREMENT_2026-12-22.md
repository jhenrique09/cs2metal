# A frame on the processor call by call, and asking a kqueue without waiting, 22 December 2026

## Status

Measured on 22 December 2026 on the owner's Apple M1 Max, macOS 27.2, on a
display of 2560 by 1440 at 165 Hz, with the native arm64 host built from the
checkout at commit `01b8e9a` and MoltenVK at commit `5189f8de` with the patches
of `tools/moltenvk/` at level 6. Every boot was offline, with `-insecure`,
under the authorization in `AGENTS.md`; the owner's video settings were put
back afterwards. The owner's other programs were running, so boots are compared
in alternating pairs. It follows
[the measurement of the same night](INDIRECT_COUNT_MEASUREMENT_2026-12-22.md),
which left the main thread as the limit and its system calls unmeasured.
Not edited after the fact.

## Questions

1. Once the GPU no longer limits every frame, what does a frame wait for?
2. What do the host's system calls and Vulkan calls cost a frame, call by call?
3. Is any of that cost the host's own doing?

## Method

- **The view.** As before: `de_dust2`, bombsite A, no bots, a fixed place and
  direction, `+fps_max 0`, a window, every video setting at its lowest, 1280 by
  720.
- **The timeline.** A host built for the test, not in the tree, notes the
  start and the end of every system call and every Vulkan call of every thread
  for two seconds, about 380 frames, and sums them by thread. A span inside
  another takes a lock the outer one pays for, so only innermost spans are
  read as durations.
- **The GPU.** The driver built for the tests of the night before, with the
  GPU's timestamps on every Metal pass, three seconds.
- **The calls alone.** Small native programs, each timing 200,000 repetitions
  of one macOS call on this Mac.
- **The change.** Two host binaries, one built from the checkout and one with
  the change, in alternating boots over thirty seconds.

## Results

### What a frame waits for

At 200 to 215 frames a second:

- **One frame in three carries a simulation tick**, 64 a second, and takes the
  main thread about 2.8 ms longer: the median frame is 4.1 to 4.2 ms and the
  ninetieth percentile 7.3 ms. (CONFIRMED)
- **A frame without a tick waits for the GPU.** The GPU is idle 0.13 ms before
  the frame's large command buffer at the median, and works 3.9 ms on it, in
  about 94 Metal passes. (CONFIRMED)
- **A frame with a tick waits for the main thread**; the GPU is idle 3.3 ms
  before it at the ninetieth percentile. (CONFIRMED)
- **The render thread is not the limit.** It calls `vkQueueSubmit` twice a
  frame, 1.9 ms together, in which MoltenVK encodes the frame; then it waits
  about 0.5 ms for the main thread. `vkWaitForFences` takes 0.2 ms and the
  present 18 µs. (CONFIRMED)
- **The frame records about 6,800 Vulkan calls on four threads**, 2,440 of
  them on the render thread, where they take 0.4 ms of host time together.
  (CONFIRMED)

The main thread, the render thread, and the GPU each need about 4 ms a frame,
so removing a cost from one of them moves the frame rate by less than the cost.

### The main thread's system calls

Per frame, on the main thread:

| Call | A frame | Each | A frame |
| --- | --- | --- | --- |
| `futex`, waking | 53 | 7.4 µs | 0.39 ms |
| `epoll_wait`, timeout zero | 12.2 | 15.8 µs | 0.19 ms |
| `epoll_wait`, no timeout | 3.7 | waits | 0.55 to 0.6 ms |
| `futex`, waiting | | waits | 0.49 ms |
| `read` of an event descriptor | 7.9 | | |
| `epoll_ctl` | 6.5 | | |
| `epoll_create1` and its `close` | 3.7 | | |

- **The waits end when a worker writes an event descriptor**; from the write
  to the main thread running again takes 5 µs at the median and 17 µs at the
  ninetieth percentile. (CONFIRMED)
- **Twelve times a frame the game asks an epoll descriptor what is ready,
  without waiting, and nothing is; each answer takes 15.8 µs.** (CONFIRMED)

### What macOS takes for the question

Nothing ready, one descriptor registered, native code:

| Call | Each |
| --- | --- |
| `kevent`, a timeout of zero | 11.4 to 11.7 µs |
| `kevent64`, a timeout of zero | 11.4 µs |
| `kevent64`, `KEVENT_FLAG_IMMEDIATE` | 0.49 µs |
| `kevent64`, `KEVENT_FLAG_IMMEDIATE`, an event ready | 0.25 µs |
| `poll` of two descriptors, a timeout of zero | 7.7 µs |
| `poll` of two descriptors, one ready | 0.69 µs |
| `select`, a timeout of zero | 0.31 µs |
| `kqueue` and `close` | 0.48 µs |
| `kqueue`, two registrations, and `close` | 1.23 µs |

- **A `kevent` with a timeout of zero and nothing ready costs as much as a
  wait that ends at once**, twenty times the scan that
  `KEVENT_FLAG_IMMEDIATE` asks for. (CONFIRMED)
- **A kqueue that has taken `kevent` registrations refuses `kevent64`**, so
  the two cannot be mixed on one descriptor. (CONFIRMED)
- **Making and closing an epoll descriptor is cheap**; the nineteen a frame
  counted the night before are not worth removing. (CONFIRMED)

### The change

The host's epoll descriptors are driven through `kevent64`, and every
`epoll_wait` begins with an immediate scan; it waits only when that finds
nothing and the timeout is not zero.

| Pair | Before | After |
| --- | --- | --- |
| First | 212.5 | 208.6 |
| Second | 201.8 | 212.7 |
| Third | 213.1 | 215.5 |

- **The call falls from 11 µs to under 1 µs**; a test holds it under 4 µs and
  fails with a timeout of zero in its place. (CONFIRMED)
- **Frames a second: 209.1 before and 212.3 after on average, 1.5%, within
  the spread between boots.** The cost removed, about 0.17 ms, is on the
  frames that carry a tick. (three pairs)

### What did not help

One or two boots each, beside boots without the change at 199.2 and 202.3
frames a second:

| Change | Frames a second |
| --- | --- |
| `MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS=0`, encoding on MoltenVK's own thread | 197.8, 204.8 |
| A `futex` wait that spins 20 µs before it sleeps, in a host built for the test | 199.4 |
| The same, 50 µs | 189.8, 209.9 |
| The same, 100 µs | 197.9 |

The spinning took up to 173 seconds of processor time in a boot that takes 132
without it. With `FEX_TSOENABLED=0`, which would have shown what the
processor's memory order costs, the game presents nothing.

## Interpretation

- The frame at this view is balanced: the main thread, the render thread, and
  the GPU take about the same time, and two frames in three wait for the GPU.
  No single cost on the processor is worth more than a few percent.
- The host's one cost of its own on the main thread was the question without a
  wait, answered through a call that parks the thread. It is fixed; it is
  worth most where the main thread limits every frame, on a Mac with a faster
  GPU.
- Waking a thread costs 7.4 µs fifty-three times a frame. That is macOS's
  price for `__ulock_wake`, and the game's choice to wake that often.

## Open

- `poll` with a timeout of zero has the same cost, 7.7 µs; the game does not
  call it every frame in an offline match, and it was left as it is.
- What a `futex` wake costs natively, apart from the host's translation, was
  not measured.
- The frame rates are from a machine doing other work.
