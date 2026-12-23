# The SDL bridge

## Status

Design and first implementation for roadmap step E1, 27 November 2026. Describes
`guest/shims/libSDL3.so.0.c`, `crates/cs2metal-shimgen`, and
`crates/cs2metal-linux/src/sdl.rs`.

## What the game needs from SDL

The Linux build ships SDL 3 as `game/bin/linuxsteamrt64/libSDL3.so.0`, a
development build of SDL 3.5.0. The engine's tier-0 module loads it with `dlopen`
and resolves about 140 functions by name; the Panorama UI module links about 30
more, with the symbol version `SDL3_0.0.0`. Together they cover the window, the
display modes, keyboard, mouse, gamepads and haptics, the clipboard, message
boxes, audio streams, and the Vulkan surface. (CONFIRMED from the modules' dynamic
symbols and strings, read locally, 27 November 2026; the names are SDL's public
API.)

## Design

Like the [Steam bridge](STEAM_BRIDGE_DESIGN.md), the bridge replaces one library
at the boundary and leaves the game's own code alone:

1. cs2metal serves its shim wherever the guest opens a `libSDL3.so.0`. The game's
   file is never read or changed.
2. The shim exports every function the game's SDL exports, with the same version.
   Its list is read from the game's own `libSDL3.so.0` by `cs2metal shims`,
   which writes the shim before every start, so it always matches the game's
   version. The C source is the reference the writer is tested against (with
   `tools/sdl-shim-names.sh` and `tools/guest-shims.sh`, which build it with
   clang); the writer produces the same library without a compiler.
3. The shim's constructor makes the private system call `0x43530002`. The host
   loads an x86-64 SDL 3 for macOS into its own domain and fills the shim's table,
   by name, with host thunks into it.
4. SDL 3's ABI is the same on x86-64 Linux and macOS (both System V), so structures
   such as `SDL_Event` and `SDL_AudioSpec` cross the bridge unchanged, and so do
   variadic calls, since the host thunk keeps `rax` and the stack arguments.

The host SDL is, by default, the universal SDL 3 framework of the newest Vulkan
SDK (3.4.16 in SDK 1.4.363.1); `CS2METAL_SDL3` names another. It lacks 32 of the
game's 1,302 functions, none of which the game resolves: extended reality, GDK,
notifications, and a few string helpers. Those entries point at a stub that
names the call.

### Wrapped functions

| Function | Why it is wrapped |
| --- | --- |
| `SDL_SetLogOutputFunction` | The game's log function is guest code. Host SDL calls a host wrapper, which runs the game's function through a guest thunk on a guest thread, and writes to standard error on any other thread |
| `SDL_AddEventWatch`, `SDL_RemoveEventWatch` | The watch is guest code, called the same way; events pushed on host-only threads skip it |
| `SDL_SetClipboardData` | Its callbacks are guest code, called on the guest's main thread |
| `SDL_OpenAudioDeviceStream`, `SDL_DestroyAudioStream` | A stream callback would run on host SDL's audio thread, which runs no guest thread, and running it on another thread while SDL holds the stream's lock would deadlock. The stream opens without it; a guest thread the shim starts asks the host for each call to make, and the host hands it one whenever a playback stream's queue falls below 40 ms, or a recording stream has data, as SDL's device thread would. Two things SDL guarantees a callback are kept. The device starts paused, and no call is made until the game resumes it: the game finishes setting up its side in between, and its callback divided by a still-zero frame size when called earlier. The stream is locked on the callback thread around each call: the game's callback unlocks the stream while it mixes and locks it again before it returns, so without the lock taken first, the game's own lock was never released and SDL's device thread waited on it forever, in silence. Calls are at least 10 ms apart, about half the time SDL's device thread leaves between two: the game's callback keeps its own, smaller reserve and does not always queue what it is asked for, and asked again at once it was called in a loop that never slept (a sample of a match showed the callback thread busy in every sample; with the pace, in client boot 70, it waited in 43 of 69). `CS2METAL_SDL_TRACE=1` logs the stream's format and device, counts the calls, and counts what the game does with the stream: the bytes it queues with their peak sample, its clears, flushes, pauses, and resumes, the peak of the mix SDL hands the device, through a postmix callback, and the times the pump found a playing stream's queue empty. It names the game's calls of `SDL_Init` and `SDL_InitSubSystem` with their flags: the game asks for video, then audio, and for no joystick or gamepad system. For input it counts the events the game takes by type, names the game's calls for relative mouse mode, mouse grab, text input, the cursor, and hints, with the guest code that made them, and names each change of the keyboard focus, the mouse focus, and the window's flags |
| `SDL_PumpEvents`, `SDL_PollEvent`, `SDL_WaitEvent`, `SDL_WaitEventTimeout` | These ask AppKit for the application's events, which AppKit hands out on the main thread only: from any other it ends the process. On Linux any thread may pump, and the game does: with KosmicKrisp on a first start, on 27 November 2026, its presents came two seconds late while shaders were compiled, the game waited for one on another thread and pumped there, and the process ended with an uncaught AppKit exception. Off the main thread these now hand out only what is already in SDL's queue, read with `SDL_PeepEvents`, which does not pump; a wait sleeps a millisecond between looks until its timeout. The main thread's next pump takes AppKit's events. The first such call is named in the log, once. On the main thread they are host SDL's |
| `SDL_PumpEvents` | With `CS2METAL_SDL_TRACE=1`, the call is also timed, and one of 3 ms or more is named with the time of day. This is where host SDL takes the application's events from AppKit, on the game's main thread; the game's console log reported its event processing as slow, 7 to 18 ms, fifteen times in one online match of 27 November 2026. `SDL_PeepEvents` is timed the same way, with host SDL's part and the bridge's own look at the window apart |
| `SDL_SetCurrentThreadPriority` | "Normal" and "high" are answered by the host: the thread stays in the user-interactive class every guest thread has, and host SDL is not asked. The game asks normal for its main thread and high for its render thread; host SDL makes those the pthread priorities 37 and 45 on macOS, under the 47 of the class, so the thread every frame waits on ran below the pool threads it wakes, and one wake in five moved it to another processor. A round with nine bots presents 5 to 7% more frames with it, and 10% more with four performance cores taken ([measurement](THREAD_PRIORITY_MEASUREMENT_2026-12-22.md)). "Low" and "time critical" go to host SDL, and so does every request with `CS2METAL_NO_QOS` or from a thread macOS will not take back into the class |
| `SDL_MinimizeWindow` | Not done. The game minimizes its window when it loses the focus, and a process started from a terminal starts without it; on macOS a minimized window has no drawable, so the window went to the Dock at once and stayed there. `SDL_VIDEO_MINIMIZE_ON_FOCUS_LOSS` is also set to 0 in the host environment |
| `SDL_SetWindowIcon` | Not done. Under Cocoa, host SDL makes the surface the application's icon, and the game hands it its own square bitmap: the Dock showed that bitmap edge to edge in place of the bundle's icon, which sits on the rounded square of a macOS icon (seen by the owner on 30 November 2026). A window has no icon of its own on macOS, so nothing else is lost |
| `SDL_CreateWindowWithProperties` | The window is given the number property `SDL.window.x11.window`, holding its SDL window id. The game keeps its windows by that operating system handle, and its input system finds the window again through it before asking for relative mouse mode or text input. Host SDL's video driver is Cocoa and sets no such property, so the handle read as zero, the window as null, and those calls failed: the pointer stayed visible and free in a match and the console took no text. Nothing else in the game reads the number. The window is also raised once made, since the process does not come to the front by itself. Last, the window is handed to the window server at once, as below |
| `SDL_ShowWindow`, `SDL_RaiseWindow` | The call, then `[CATransaction flush]` on the main thread. AppKit sends a window's contents to the window server when the main thread next returns to its run loop, which under SDL is the next time the game takes its events, and the game loads for many seconds after making its window without taking one. Until then the window server holds an empty window and gives a click on it to what lies behind: the desktop or another application, which takes the keyboard focus. The game mutes its sound without the focus, so it came up silent until the owner switched back to it (28 November 2026: the system log of three starts shows the owner's clicks on the loading window making Finder or the editor the front application). A window of host SDL 3.4.16 that is made and never pumped is not the window `+[NSWindow windowNumberAtPoint:belowWindowWithWindowNumber:]` finds at its own centre; after the flush it is, and one made hidden needs the flush after it is shown |
| `SDL_SetWindowSize`, `SDL_SetWindowPosition`, `SDL_SetWindowBordered`, `SDL_SetWindowFullscreen`, `SDL_SetWindowFullscreenMode`, `SDL_SyncWindow`, `SDL_RestoreWindow`, `SDL_DestroyWindow`, `SDL_PeepEvents` | The game's video settings offer a window and a "full screen window". For the second it makes a borderless window as large as the display, or asks SDL for full screen, and on Linux the window manager does the rest. On macOS the Dock and the menu bar stayed in front of the borderless window. After each of these calls, and a few times a second where the game takes its events, the bridge looks at the window: while it is shown and either held full screen by SDL or borderless and as large as its display, the application's presentation options hide the Dock and the menu bar, and otherwise they are the default again. `SDL_VIDEO_MAC_FULLSCREEN_SPACES` is also set to 0 in the host environment: in a full-screen Space, changing the display mode left the window with a title bar while SDL reported it full screen |
| `SDL_ShowMessageBox`, `SDL_ShowSimpleMessageBox` | The game shows its fatal errors in a message box, from the thread that met the error, while its main thread sleeps until that thread is done. Host SDL shows a message box on the main thread and, from any other, waits for the main thread to run it: that wait never ended, the box never appeared, and the game stayed on a black screen with its error unseen (seen on 27 November 2026, when the game could not open its package files under a limit of 256 open files). The message now always goes to the log. On the main thread SDL shows the box. From any other the host shows it as a system alert, which needs no thread of its own, offers up to three of the box's buttons, and closes after two minutes if nobody answers; the game is told the button taken, or the one its Escape key chooses |
| `SDL_IOFromFile` | A Linux path: it goes through the installation overlay |
| `SDL_Vulkan_LoadLibrary` | The game would name its Linux loader. Host SDL loads the macOS Vulkan loader, by default the newest Vulkan SDK's, which finds MoltenVK through the SDK's driver manifest unless `VK_DRIVER_FILES` is set |

A guest callback runs through the guest thunk (`Bridge::guest`): GS switches to
the guest's control block for the call, and back. Host code finds the thread's
host block through a pthread TSD slot. A host thread that never ran guest code has
no guest state, so the wrappers keep guest callbacks off such threads.

### Quitting

SIGTERM and SIGINT (Ctrl-C in the terminal that started the game) used to end the
process where it stood. They now set a flag, and where the game next takes its
events the bridge pushes SDL's quit event, the one closing the window sends, so the
game shuts itself down. The default action is put back at the first signal, so a
second one ends a game that does not quit. A process ended in the middle of its work
leaves what it was writing as it was; after test boots ended that way, the next
start spent two minutes compiling its Metal shaders again (INFERRED: the order of
events fits, the cause is not isolated). In client boot 70 the game shut itself
down two seconds after SIGTERM, with exit status 0.

### The main thread

macOS requires windows and events on the process's main thread. cs2metal starts
the guest on the thread `cs2metal run` was started on, which is the process's
main thread, so the game's own main thread is where host SDL creates its window
and pumps its events. A guest thread that pumps elsewhere gets the queued events only (see
`SDL_PumpEvents` above).

## What remains

- **A fatal error does not end the game.** After its message is answered, the
  game's tier-0 library ends the process on purpose with a write to address zero,
  so that its crash handler writes a minidump. Under cs2metal the thread that
  makes that write stops there and the process lives on, with its window black:
  client boots 82 to 84 of 27 November 2026, where the error was forced with a
  hard limit of 300 open files. The host's handler for fatal signals did not run
  and no crash minidump was written. Why the fault does not arrive as a signal is
  not known yet; it belongs with the guest's signal handlers, which are not built.
  Until then a game that has shown a fatal error must be quit by hand.
- Other callbacks on host-only threads, such as SDL timers, could use the same guest
  callback thread.
- `SDL_Vulkan_CreateSurface` takes a `VkInstance`, which must be the host's, so the
  game's Vulkan calls must reach the macOS loader too. That is step F2.
