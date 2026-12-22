# The main thread's translated code, and a store in every block, 22 December 2026

## Status

Measured on 22 December 2026 on the owner's Apple M1 Max, macOS 27.2, on a
display of 2560 by 1440 at 165 Hz, with the native arm64 host built from the
checkout at commit `6c43515`, FEXCore at commit `1c4f04b7` with the macOS
port's patch, and MoltenVK at commit `5189f8de` with the patches of
`tools/moltenvk/` at level 6. Every boot was offline, with `-insecure`, under
the authorization in `AGENTS.md`; the owner's video settings were put back
afterwards. Boots are compared in alternating series. It follows
[the measurement of the frame's calls](EPOLL_POLL_MEASUREMENT_2026-12-22.md),
which left the main thread's translated code as what limits one frame in
three. Not edited after the fact.

## Questions

1. Where is the main thread's processor time, in a match?
2. What are the samples the guest profile gives to the system call stub?
3. Does FEXCore's translated code do anything the host has no use for?

## Method

- **The view.** As before: `de_dust2`, bombsite A, no bots, a fixed place and
  direction, a window, every video setting at its lowest, 1280 by 720;
  `+fps_max 0`, or `+fps_max 120` where the work of a frame must be the same in
  every boot.
- **The profile.** `CS2METAL_GUEST_PROFILE`, a sample of every running guest
  thread each millisecond, read between two copies of its file taken thirty
  seconds apart in the match. A host built for the test also notes the host
  address of each sample it cannot give to a guest instruction, and the
  instructions there.
- **A system call alone.** Guest programs assembled by hand, with no compiler:
  a loop of a call through the slot at `fs:0x20`, as the rebuilt glibc makes
  one; a loop of a call to a `ret`. Run with `cs2metal exec`.
- **The change.** FEXCore built three ways in a copy of its tree: as it is,
  with no check of the interrupt page, and with the check once a block where
  it was twice. Then the patch of this commit, applied by `tools/fex-build.sh`
  to the same copy.
- **The processor's time for a frame.** At 120 frames a second the game does
  the same work in every boot, so the processor time of the process over
  twenty seconds compares what a frame costs.

## Results

### The main thread

Of 15,693 samples of the main thread on a processor:

| Where | Share |
| --- | --- |
| The game's modules and the libraries they load, translated | 71% |
| At the entry of a translated block, not yet in it | 7.5% |
| glibc and the dynamic linker, translated | 4% |
| The kernel, waking a thread (`__ulock_wake`) | 4.6% |
| The kernel, entering and leaving a wait (`kevent64`, `__ulock_wait2`) | 5.2% |
| The rest of the host: the host calls, the system calls, FEXCore's lookups | 8% |

- **No module holds a fifth of it**; the largest holds 20%, eight hold more
  than 3% each. (CONFIRMED)
- **A tenth of the main thread's time is the kernel's, for the job threads it
  wakes 53 times a frame and waits for.** (CONFIRMED)

### The samples at the stub

The profile gave 7.5% of the main thread's samples to the `ret` of the system
call stub, where a system call takes 20 ns:

| Guest loop | An iteration |
| --- | --- |
| `getpid` through the slot at `fs:0x20`, 20 million | 20 ns |
| A call to a `ret`, 300 million | 1.4 ns |

- **They are not the stub's.** FEXCore finds the guest instruction of a host
  address from the block the thread last entered, and falls back on the
  thread's stored `rip`, which the last system call left at the stub. 97% of
  the samples that fell back were at the first instruction of a block's
  entry, before the block has recorded itself: where a thread waits for a
  mispredicted indirect branch or for code not in the cache. (CONFIRMED, 898
  samples)

### The store in every block

A block's entry was, in the host's instructions: an address taken, stored in
the thread's state, then the same store of zero to another page of that state,
twice.

- **The macOS port turns on, always, a check FEXCore has for its gdbserver:**
  every block a branch can reach stores to the thread's interrupt page, so
  that a frontend can stop the thread there by protecting the page. A block
  entered at its entry point stores twice. (CONFIRMED, in the port's patch)
- **cs2metal's frontend never protects the page.** A guest thread leaves
  translated code only through a system call of its own. (CONFIRMED, in the
  source)

Processor time of the process over twenty seconds at 120 frames a second, and
a loop of 300 million calls:

| FEXCore | Processor time | The loop |
| --- | --- | --- |
| As it was | 50.83 s, 51.10 s | 0.44 s |
| The check once a block | 50.67 s, 50.76 s | 0.40 s |
| No check | 49.66 s, 49.79 s | 0.39 s to 0.40 s |

Frames a second with `+fps_max 0`, as it was and with no check, in pairs:

| Pair | As it was | No check |
| --- | --- | --- |
| First, while this session ran tests | 199.3 | 219.2 |
| Second, the same | 195.1 | 208.9 |
| Third | 212.7 | 216.0 |
| Fourth, the patch of this commit | 212.0 | 211.7 |
| Fifth, the same | 212.1 | 217.8 |

- **Without the check a frame costs 2.4% less processor time**, the main
  thread 42% to 43% of a processor where it took 43% to 47%. (CONFIRMED, two
  boots each)
- **Frames a second: 212.3 against 215.2 in the three quiet pairs, 1.4%.**
  (within the spread between boots)
- **The picture is the same**: 14,076 and 22,508 of the window's 3.7 million
  pixels differ by more than 8 levels between a boot with the patch and one
  without, and 22,284 between two without. The fixtures give the output they
  give on Linux. (CONFIRMED)

## Interpretation

- The main thread's time is spread over the whole of the game; nothing in the
  host stands out on it any more. The translated code itself is the cost, and
  with it the processor's memory order kept in software
  ([measurement](HARDWARE_TSO_MEASUREMENT_2026-12-02.md)).
- The stores to the interrupt page were for a mechanism this host does not
  have. `native/fex/interrupt-check-off.patch`, cs2metal's first patch of
  FEXCore, leaves the check off; a test holds the frontend to not using the
  page.
- A fortieth of the processor is little at a view where the GPU limits two
  frames in three. It counts where the processor limits every frame: a match
  with players, a Mac with a faster GPU.

## Open

- What the entries of blocks wait for, mispredicted branches or code out of the
  cache, was not told apart; 7.5% of the main thread is there.
- The frame rates are from a machine doing other work.
