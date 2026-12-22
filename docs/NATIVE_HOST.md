# The native arm64 host

## Status

Current on the `native` branch, as built on 28 November 2026, by the
[native route decision](NATIVE_ROUTE_DECISION.md). It runs every Linux fixture
(`apps/cs2metal/tests/exec.rs`) with the same output as on Linux, in an arm64
process with no Rosetta, and the game's three bridges bind to the native arm64
SDL 3, Vulkan loader with MoltenVK, and Steam client library; see the record of
the first native boots for how far the game gets.

## Trying it

```bash
tools/fex-build.sh                     # FEXCore for macOS, once (a few minutes)
cargo build --release -p cs2metal      # the arm64 host, with FEXCore linked in
./run.sh -native                       # the game, offline; arguments go to the engine
```

`run.sh -native` starts the checkout's arm64 build with the checkout's guest
library, always with `-insecure` and without the Steam overlay. It runs the
build from a bundle of its own, `target/release/native/Counter-Strike 2.app`, made on
the way: macOS offers Game Mode only to a bundled game, and Metal keeps a
bundle's shader cache apart, where a bare program shares one cache with every
other bare program, any of which can empty it. The installed
Rosetta host is not touched and stays what `run.sh` starts without the option.
The first start of a new build shows a black screen for some minutes while
MoltenVK compiles its pipeline cache for Metal; it is not stuck.

## What it is

The same `cs2metal` program, built for `aarch64-apple-darwin` with FEXCore linked
in. `tools/fex-build.sh` builds FEXCore once; `crates/cs2metal-fex` links it, with
cs2metal's frontend (`native/fex/frontend.cpp`), whenever FEXCore is found in
`~/cs2-metal/src/fex-native` (or `CS2METAL_FEX_DIR`). Without it the arm64 build
is as before and refuses to run guest code.

FEXCore is FEX's at a pinned commit, with the macOS port's patch and then the
patches of `native/fex/`, cs2metal's own. Run again, `tools/fex-build.sh`
applies to its tree the patches added since and rebuilds. There are four:

- `interrupt-check-off.patch` leaves out a store that the port had every
  translated block make to a page of the thread's state, for a way of stopping
  threads that this frontend does not use
  ([measurement](JIT_INTERRUPT_CHECK_MEASUREMENT_2026-12-22.md)).
- `tsc-without-host-address.patch` reads the guest's time-stamp counter from
  the host's timer alone. The port also loads an offset from an address the
  frontend gives; this frontend has none to add, and the address it gave, of a
  zero in its own image, made every block that reads the counter good for one
  run of the host only.
- `patchable-immediate-as-loaded.patch` has a compiled block load an immediate
  that FEXCore's disk cache may patch as a block loaded from the cache does,
  sign-extended from the guest's bytes. The two forms agree in the bits that
  count, but with them apart the cache's validation reported one block in ten
  as different; with them alike it reports none.
- `larger-code-buffers.patch` lets the buffer the threads translate into grow
  to 512 MB, from 64, where FEXCore's goes from 16 to 128. A buffer that
  fills is not grown: a larger one is started and what the full one held is
  translated again when it next runs, and the client fills one of 128 MB
  within minutes. Threads that fill one together now share the next, where
  each started its own. The patch also counts the code written and the
  buffers started ([measurement](CODE_BUFFER_MEASUREMENT_2026-12-22.md)).

FEXCore's disk cache, which keeps each translated block in a file for later
runs, is on when `CS2METAL_TRANSLATIONS` names a directory by an absolute
path ([decision](TRANSLATION_CACHE_DECISION.md)). The host keeps a build's
translations in a directory named by the build, and in it one named by the
memory order and the ratio of the time-stamp counter:
`<directory>/<the executable's UUID>/software-order-125-3/`. `run.sh` and the
launcher's app set the variable to `~/cs2-metal/data/translations` unless the
environment already has it; set to nothing, it keeps none.

```
┌ guest: x86-64 Linux code, translated by FEXCore ────────────────────────┐
│ ld.so and glibc 2.31 (rebuilt) · the program and its libraries          │
│ call *%fs:0x20 ──▶ stub "syscall; ret"     vDSO ──▶ host call entries   │
├ host: aarch64-apple-darwin ─────────────────────────────────────────────┤
│ frontend: one FEXCore thread per guest thread, system calls, host calls,│
│           alignment watch                                               │
│ cs2metal-linux: the Linux system call layer, shared with the Rosetta    │
│           host; guest memory on 16 KiB pages (gmem)                     │
└ macOS ──────────────────────────────────────────────────────────────────┘
```

## How each part of the Rosetta host maps here

| Rosetta host | Native host |
| --- | --- |
| T-001 rewrites `fs` prefixes to `gs` | Nothing is rewritten: `fs` is a register of the translator, set by `arch_prctl(ARCH_SET_FS)` |
| The GS bridge and the system call entry | The slot at `fs:0x20` holds a guest stub, `syscall; ret`, in a page of x86 code the frontend writes; FEXCore hands the `syscall` to the frontend, which calls the same `syscall::handle` |
| `run_guest_thread` and `leave_guest_thread` | `clone` starts a host thread that runs a new FEXCore thread from the child's `rip` and `rsp`; `exit` marks it, and its `rip` goes to a `hlt`, where FEXCore leaves `ExecuteThread` |
| Modules mapped from their files | `gmem` maps 4 KiB-aligned segments on 16 KiB host pages, copying where they do not line up |
| The vDSO jumps to neutral host functions | The vDSO jumps to host call entries |
| Host thunks | Host call entries: `mov r11, id; jmp` to FEXCore's thunk instruction, which calls the native function with the guest's registers in memory |

## Guest memory

The guest maps memory at 4 KiB granularity, the host at 16 KiB. `gmem` keeps the
guest's view (every mapped 4 KiB page and its protection) in a table of its own:

- A mapping whose address, length, and file offset are 16 KiB-aligned, that shares
  no host page with another, and that ends inside its file, is a host mapping of
  the same kind. Anything else is anonymous memory, with the file's bytes read in.
- A host page's protection is the union of its guest pages', without execute:
  FEXCore reads guest code, it never runs it.
- A host page is mapped while one of its guest pages is.
- Every change to memory that holds or may hold code drops FEXCore's translations
  of it.
- FEXCore is told, of an address it is about to decode, the whole executable
  mapping the address is in, from the table. It reads guest code only inside the
  range it is told, and its disk cache takes a block only if all of it lies in
  one: told a page at a time, as it was until 22 December 2026, the cache missed
  every block that crosses a page. A thread remembers the last mappings it was
  told until memory that holds code changes; an address the table does not know
  as code (the frontend's own stubs) is answered with its page, as before.

## Host calls

`hostcall::call` moves a call's arguments from the x86-64 System V convention to
AAPCS64: `rdi`, `rsi`, `rdx`, `rcx`, `r8`, `r9`, and two words of the stack to `x0`
to `x7`; eight more words of the stack to the host stack; `xmm0` to `xmm7` to `v0`
to `v7`. Results come back from `x0`, `x1`, `v0`, and `v1`. That serves every
function whose arguments are scalars and pointers, eight or fewer of each class (or
more, when each extra one takes eight bytes), and that is not variadic.

## The bridges

The SDL, Vulkan, and Steam bridges are the Rosetta host's, through
`crate::bridge::Bridge`, which makes host call entries on this host:

- Each bound function is a host call entry to the native library's function.
- A Steam interface object reaches the guest as a proxy, `[vtable, object]`,
  whose vtable's slots are host call entries that read the real object's method
  at the time of the call and pass the real object as `this`.
- A callback the guest hands to a native library (an SDL event watch or log
  output, a Vulkan debug messenger) is one of 4096 FEXCore trampolines: native
  code that runs the guest function nested in the guest thread that is in a host
  call, as a FEXCore thread of its own, its arguments moved back to the x86-64
  convention.
- A guest function handed to the Steam client library as an argument (the
  game's `libsteam_api.so` gives it a hook at start, which it calls later from
  inside other calls) is passed as one of those trampolines too. The Steam
  bridge's entries look at their six register arguments: a pointer into guest
  code that is not a C string becomes a trampoline. Without that, the native
  library jumps to x86 code and the thread never comes back; that was the hang
  on quitting, and sometimes at start, seen on 28 November 2026.
- Vulkan commands are not recorded on the guest's side: the recording functions
  are host code that only the Rosetta host's guest can call directly. Each
  command is a host call.

## The time-stamp counter

The guest is told its time-stamp counter runs at 1,000 MHz, as on the Rosetta
host, and the engine reads it: the tier0 and engine modules hold 90 `rdtsc`
instructions between them. The macOS port of FEXCore makes `rdtsc` from the
host's counter, `CNTVCT_EL0`, times a numerator and divided by a denominator,
with a 64-bit multiply in the translated code. The frontend first gave it
1,000,000,000 over the counter's 24,000,000 Hz. The product then passed 64 bits
every 768.6 seconds of the Mac's uptime, and at each of those instants the
guest's counter went back by 768.6 seconds: on 28 November 2026, 3 hours 23
minutes after a restart, the counter as the guest saw it stood at 678 seconds
where the true one stood at 12,207, having gone back fifteen times, once in the
middle of a session the owner played online and left a minute later reporting
movement that was rolled back. The frontend now gets the ratio in lowest terms
from `cs2metal_fex::tsc_ratio`, 125 over 3, which lasts 194 years of uptime.

## Two things macOS does that a translator must know

Both measured on an M1 Max with macOS 27.2.1, 28 November 2026.

- **No signal for a misaligned ordered access.** An `ldapur`, `ldar`, or `stlur`
  whose 8 bytes cross a 16-byte boundary does not raise SIGBUS in a native arm64
  process: the kernel records the alignment fault in the thread's exception state
  (ESR `0x92000021`) and runs the instruction again, for ever. FEXCore's memory
  order uses those instructions and rewrites one in place when it faults, which
  on Linux arrives as SIGBUS. The frontend's alignment watch reads the exception state of
  each guest thread that is in translated code every half millisecond
  (`CS2METAL_ALIGN_WATCH_US`). A thread whose last exception is an alignment
  fault at the very address its current instruction accesses gets an
  asynchronous signal at once, which the kernel does deliver, and its handler
  lets FEXCore rewrite the access. Each such instruction faults once: a boot
  into a match rewrites about seven thousand.
- **Reading a file into its own mapping deadlocks.** `pread` from a file into a
  page that is a private mapping of the same file never returns, and the process
  cannot be killed, not even with SIGKILL; it and every later reader of the file
  hang until the Mac restarts. `gmem` therefore turns such a page into anonymous
  memory, keeping its bytes, before it reads into it.

## Diagnostics

| Variable or signal | Reports |
| --- | --- |
| `CS2METAL_MAPS=1` | Each file mapping, and whether it was copied |
| `CS2METAL_TRACE=1` | Every system call, as on the Rosetta host |
| `CS2METAL_HOSTCALL_TRACE=1` | Every host call: the native function's symbol, its first six arguments, the guest's return address, and the result |
| `SIGUSR2` | Where each interrupted guest thread is: its guest `rip`, its registers, and the alignment counters; `CS2METAL_WHERE_CODE=1` adds the host instructions around it |
| `CS2METAL_GUEST_PROFILE=<file>` | Where the guest threads spend their processor time: a sampler stops each running guest thread every millisecond (`CS2METAL_GUEST_PROFILE_US`) and counts the guest `rip` of the block it runs, or the host function outside translated code. The file is rewritten every ten seconds; `tools/guest-profile.py <file> <boot log>` sums it by guest module, given the same boot's log with `CS2METAL_MAPS=1` |
| `CS2METAL_FEX_LOG=1` | FEXCore's own messages |
| `CS2METAL_FEX_STATS=<file>` | What FEXCore compiled and what its disk cache answered, summed over the guest threads, a line every two seconds: the blocks compiled, the time in the compiler's entry in all and on the busiest thread, the cache's hits, misses, and time of lookups, how many times a thread was to run a block its own table did not have, and the megabytes of code written to FEXCore's code buffers with how many were started. That time is not all compiling: an entry for a block compiled already is in it, and in a match those are nearly all of it ([measurement](TRANSLATION_CACHE_CLIENT_MEASUREMENT_2026-12-22.md)). FEXCore's errors go to the file too |
| `CS2METAL_NO_HW_TSO=1` | x86's memory order in software even where the host may have the processor's ([measurement](HARDWARE_TSO_MEASUREMENT_2026-12-02.md)), to compare the two. The log's `memory order:` line says which one a run has |
| `FEX_<OPTION>=value` | Any FEXCore option, as FEX's own frontends take them: `FEX_TSOENABLED=0`, `FEX_MULTIBLOCK=0` |
