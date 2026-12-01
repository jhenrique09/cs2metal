# How late the game's input arrives, 1 December 2026

## Status

Attempted on 1 December 2026 on the owner's Apple M1 Max, macOS 27.2, with
the native arm64 host. Every boot was offline, with `-insecure`, under the
authorization in `AGENTS.md`. It asks, after Recall
(https://github.com/AsherJN/recall, version 1.6.7), whether AppKit hands the
host its input once a display update when the host is linked with the macOS 26
SDK or newer (`NSApplicationUpdateCycleEnabled`), as Recall reports, and
whether turning that off is worth it. The installed app's host (v0.1.10) is
linked with the macOS 15.5 SDK; a host built here, with 27.0. **The delay was
not measured**: the reason is below. Not edited after the fact.

## Questions

1. Per build, how long from the moment an input event is posted to the moment
   SDL hands it to the game?
2. What does taking events cost the main thread?
3. With the update cycle off, the same two.

## Method

- **Two builds of one host**: `target/release/cs2metal` (SDK 27.0) and a copy
  whose recorded SDK version `vtool -set-build-version` sets to 15.5, the
  version AppKit consults; nothing else differs.
- **The update cycle**: `CS2METAL_APPKIT_UPDATE_CYCLE=0` registers
  `NSApplicationUpdateCycleEnabled` as NO before SDL creates the application
  (`crates/cs2metal-linux/src/sdl.rs`); unset leaves AppKit's own choice.
- **The input trace** (`CS2METAL_INPUT_TRACE=1`,
  `crates/cs2metal-linux/src/input_trace.rs`): each F13 press the game takes,
  by `SDL_PollEvent`, `SDL_PeepEvents`, or an event watch, with the time on
  `CLOCK_UPTIME_RAW`; every five seconds, the time the main thread spent in
  SDL's event calls.
- **The input**: `tools/input-probe/inject.swift` posts F13 presses, a key the
  game does not bind, twenty a second for twenty seconds, each with its time on
  the same clock, then the same with relative mouse movement at 1,000 a second.

## Results

- **The main thread spends 6 to 9 ms a second in SDL's event calls**, at 110 to
  145 calls a second, in a match with no input reaching the game; about 60 µs a
  call. (CONFIRMED, two boots)
- **`SDL_PollEvent` on the main thread handed the game no event in any period
  of any boot.** The game takes its events another way. (CONFIRMED for those
  boots)
- **No posted press reached the game**, by any of the three ways. A game the
  script starts from a process in the background does not become the active
  application (macOS does not let a background process hand focus to an app it
  launches), so the posted events went to whichever application was active.
  Posting mouse movement at 1,000 a second to that application stalled the
  injector after a few hundred events. (CONFIRMED that nothing arrived;
  INFERRED that focus is why)
- So no delay, for either build, with or without the update cycle, is known.

## Interpretation

- The measurement needs the game to be the active application while the input
  is posted, which on this Mac takes the owner: a click into the game's window
  once it is in the match, then the injector, for each of the three builds. The
  trace, the injector, the stamped build and the switch are ready for that.
- Reading the mouse directly (Recall's way) was not measured: that needs a real
  mouse in the owner's hand, and the owner's decision.
