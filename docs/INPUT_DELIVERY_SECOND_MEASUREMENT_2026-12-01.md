# How late the game's input arrives, second measurement, 1 December 2026

## Status

Measured on 1 December 2026, later the same day as the
[first attempt](INPUT_DELIVERY_MEASUREMENT_2026-12-01.md), on the owner's Apple
M1 Max, macOS 27.2, the display at 60 Hz, with the native arm64 host built
here (linked with the macOS 27.0 SDK) and AppKit's update cycle left as it
chooses. The input was the owner's own mouse and keyboard. Every boot was
offline, with `-insecure`, under the authorization in `AGENTS.md`. The owner
stopped the series after the first complete boot, so the build stamped as SDK
15.5 and the update cycle off were not measured. Not edited after the fact.

## Questions

1. How long from an input event to the game having it, with a host linked
   with a new SDK?
2. What does taking it cost the main thread?
3. Which SDK does the app the owner plays build its host with?

## Method

- **The game is active**: the script waits until the game is the frontmost
  application (NSWorkspace) before the input window.
- **The input**: the owner moved the mouse, clicked, and walked with the keys,
  for about 20 s.
- **The delay**: SDL stamps each event with the time of the operating system's
  own event. After each pump of the main thread the input trace
  (`CS2METAL_INPUT_TRACE=1`) looks at the keyboard and mouse events SDL holds,
  without taking them, and counts each event once at its age then: the delay
  from the event to the game, which takes them with `SDL_PeepEvents` right
  after. It also counts the events the game takes, and the time of the main
  thread in SDL's event calls.
- **The app's SDK**: `vtool -show-build` of the installed app's executables.

## Results

| Input, five seconds of it | Events | Median | 90th percentile | Longest |
| --- | --- | --- | --- | --- |
| Mouse motion | 146 | 4.80 ms | 7.62 ms | 19.30 ms |
| Mouse buttons | 10 | 5.16 ms | 8.16 ms | 8.16 ms |
| Keys (two periods) | 24 and 20 | 6.90 and 6.86 ms | 11.07 and 13.32 ms | 24.94 and 14.28 ms |

- **The delay from an event to the game is 0 to about 17 ms, 5 to 7 ms at the
  median**: what a delivery once a display update at 60 Hz gives. (CONFIRMED
  for this build; that the update cycle is the cause is INFERRED, the other two
  builds not having run)
- **Taking input costs the main thread little**: 8.6 to 9.3 ms a second in
  SDL's event calls with no input, 23 ms a second while the mouse moved (36
  events a second taken), at about 138 calls a second. (CONFIRMED)
- **The game takes its events with `SDL_PeepEvents`**: `SDL_PollEvent` and the
  event watches handed it none in any boot. (CONFIRMED)
- **Posted input does not reach the game even when it is active**: with the
  game frontmost, none of the injector's 184 presses reached it, and the
  injector stalled. The first attempt's reading, that focus alone was why, does
  not hold. (CONFIRMED)
- **The installed app, version 0.1.12, links its host and its launcher with
  the macOS 15.5 SDK.** (CONFIRMED)
- One boot of the series ended in a fault in translated game code (a null
  address) before its input window; it was not repeated. (OPEN)

## Interpretation

- The app the owner plays is linked with an SDK older than the one Recall
  names, so AppKit's update cycle, if it is the cause, does not apply to it,
  and switching it off would change nothing there today.
- On a host linked with a new SDK, turning it off could take a few
  milliseconds off the delay, and could cost the main thread more with a mouse
  of a high report rate; neither was measured.
- No change is made. `CS2METAL_APPKIT_UPDATE_CYCLE` stays an experiment that
  changes nothing unset. When the release workflow moves to the macOS 26 SDK or
  newer, the two remaining builds (stamped SDK 15.5, and the update cycle off)
  are to be measured first, about three minutes of the owner's input.
