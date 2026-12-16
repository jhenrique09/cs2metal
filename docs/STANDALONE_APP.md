# The CS2 Metal app

## Status

Current as of 28 November 2026. `CS2 Metal.app` (`launcher/`) sets the game
up, keeps the game and itself up to date, and starts it; `tools/package-app.sh`
builds it into a disk image, and `.github/workflows/release.yml` publishes
that as a GitHub release. The scripts of [getting started](GETTING_STARTED.md)
stay for building from a checkout and share the same files under
`~/cs2-metal`, so either can set up the game and either can start it.
Distributing the built app is the owner's
[decision](RELEASE_DISTRIBUTION_DECISION.md) of 28 November 2026.

## The host

The app carries only the native host: arm64, with FEXCore as its CPU
([native host](NATIVE_HOST.md)), in `Contents/Helpers/Counter-Strike 2.app` with the
identifier `local.cs2metal.native`. It needs no Rosetta, and the libraries it
loads (SDL 3, the Vulkan loader, MoltenVK) are carried as arm64 only.

## Why an app

The scripts need the Xcode command line tools, rustup, CMake and Ninja, the
Vulkan SDK, and Docker, and they build everything on the player's Mac. The app needs none of
them: everything that is built is built once, by CI, and carried in the app.
What the app downloads on the player's Mac is what cannot be shipped: the
game, steamcmd, and the libraries of the Steam Linux Runtime the game needs
(`tools/runtime-libraries.txt`, and libthai's dictionary), each from
Valve's servers. Of Valve's, the app carries only the game's icon
([decision](GAME_ICON_DECISION.md)).

## What the app does

| When | What |
| --- | --- |
| First start from the disk image or Downloads | Asks to be moved to Applications (`SystemCheck.moveToApplications`): from a disk image, or from the read-only copy macOS makes of an unmoved download, it can neither update itself nor be found by Steam. |
| Setup, step 2 | Checks the Mac: Apple silicon and macOS 14 or newer (no Rosetta: the host, steamcmd, and Steam are all arm64); free space where the game goes, which can be moved (an external disk works); Steam for macOS installed, set up, and signed in once, with a button that installs it from Valve's own disk image. The page reads everything again every two seconds. |
| Setup, step 3 | Downloads steamcmd, then the Linux build with `+@sSteamCmdForcePlatformType linux` and an anonymous sign-in, with its progress, speed, and time left read from steamcmd's output (run under a pseudo-terminal so that it reports as it goes); then the runtime, checked against Valve's published checksums; then writes the shims and records the integrity baseline. Pausing stops steamcmd, which resumes where it stopped. An installation made by `install.sh` is found and used as it is. |
| Setup, step 4 | Offers to add the game to Steam's library: a shortcut named Counter-Strike 2 that runs the app's program with `--play`, with the game's icon as a PNG (Steam shows no `.icns`). Steam reads that list only when it starts, so a running Steam is asked to quit, as its Quit menu item would, and opened again once neither its client nor its bootstrapper runs; a Steam that is still starting or installing an update of its client (the bootstrapper running alone) is waited for and never stopped, and `steam://exit` is not used, because a URL sent while Steam is going starts it again. Steam also lists its own Counter-Strike 2 for an account that owns it, which cannot run on a Mac; Steam's Manage, Hide this game, takes it out of the list. |
| Every start (Play, or the Steam shortcut) | Checks GitHub for a newer release of the app and, unless turned off, installs it and starts again; asks steamcmd which build Steam offers and updates the game and the baseline if it differs; opens Steam if needed and waits for it to sign in (read from its connection log), at most a minute or until told to go on; writes the shims; applies the low video preset on the first launch only (`tools/low-preset.sh`); keeps the last console log; prepares Metal's shader cache from the record of the game's pipelines (`cs2metal shaders prepare`: a moment when the cache holds the record, a replay with its progress after a change of driver or macOS, which Skip stops; [decision](SHADER_CACHE_DECISION.md)); starts the host, which records the pipelines the game creates into `data/pipelines`. |
| A download or update steamcmd ends in error | steamcmd prints only the state the game was left in (`state is 0x6 after update job`: update required and fully installed, so nothing was downloaded). On macOS it keeps its logs in Steam's folder, and `logs/content_log.txt` there says why; the app reads the game's lines written since the job began, quotes the one that gives the reason (a cancelled update or a failure before the scheduler's "result" line that follows it), and words the common ones: no space (`0x202`), no network (`0x602`), a file it could not write, Steam holding updates back while it counts the game as running, and a manifest the content servers would not give (`Failed downloading 1 manifests (No connection)`, while Steam for macOS works: a per-app firewall is the first suspect), and a manifest Steam would not grant the anonymous account the request code for (`Failed to get manifest request code, 'Access Denied'`: the network is fine). For that last kind it also quotes the content servers' own lines, which do not name the game: how many download sources Steam handed out and the servers' last failures (issue #7). `--diagnose` prints the game's last twelve lines from that log and those server lines. |
| Steam's `depotcache` loses the installed build's manifests | An update needs them, and Steam refuses them to the anonymous account (`Access Denied`), so no update or repair could get past it (issue #7). The app keeps a copy of the installed build's manifests in `data/depot-manifests/` and puts back the missing ones before steamcmd runs ([decision](DEPOT_MANIFESTS_DECISION.md)). When one was lost before there was a copy, the app moves steamcmd's `appmanifest_730.acf` aside and runs the job again, which checks every file against the current build and downloads what changed. `--diagnose` reports where they are. |
| Record shaders for every map (settings) | Prepares a start as above, then starts the game offline, in the background (a small silent window behind the others, without the focus), and takes it to each bomb and hostage map through the engine's remote console, fires five weapons and throws each kind of grenade on each, about a minute a map, and quits it (`MapTour`). Cancel quits the game. |
| While the app is open | Follows Steam: its state is read again whenever an application opens or quits, and every five seconds for signing in, so the home screen says whether Steam runs now. |
| While the game runs | Hides itself and leaves the Dock and the app switcher, so that the Dock shows one Counter-Strike 2 icon, the game's; opened again from Finder, Spotlight, or Launchpad it comes back to the Dock, shows the time played, and offers to bring the game forward or quit it. When the game ends it comes back; a game that ends within 45 seconds is reported with its log. |

Opening the app never starts the game: only Play and the Steam shortcut do
(owner's choice, 29 November 2026). The shortcut names the program inside the
bundle, `Contents/MacOS/CS2Metal`, so that `--play` reaches it however Steam
opens programs; a shortcut an earlier version wrote for the bundle becomes this
one when the shortcut is written again. Started by the shortcut, the app quits
when the game ends after its first 45 seconds, so that Steam sees the game
stop; with the app already open, the copy Steam starts asks it to play (a
distributed notification) and quits.

## How the game is started

The app starts the host bundle it carries through LaunchServices
(`NSWorkspace.openApplication`), with the host's arguments and environment,
rather than as a child process. macOS then treats the game as an application
of its own: in front, offered Game Mode, and with the timers of a foreground
application. The waits of a process that macOS treats as background end later
than the model in `crates/cs2metal-linux/src/clock.rs` assumes; that was seen
on 28 November 2026 for a process started by a background agent, where a
plain sleep of 8 ms ended about 4 ms late instead of 2. LaunchServices cannot
redirect output, so the host writes its log where `CS2METAL_LOG` says.

The plan of a start is the one `run.sh` follows, with the app's own files:
the guest's C library inside the app, the shims in `data/shims`, SDL 3, the
Vulkan loader, and MoltenVK from the app's `Frameworks` (`CS2METAL_SDL3`,
`CS2METAL_VULKAN_LOADER`, `VK_DRIVER_FILES`), and online unless offline is
chosen. The app carries one host, the native arm64 one, and offers no other
([decision](NATIVE_APP_DECISION.md)), with the Steam overlay inserted as Steam
inserts it (its renderer is universal; a setting turns it off). Before the first online start the app says what online play
risks, as the [policy](ANTI_CHEAT_AND_INTEGRITY_POLICY.md) does, and offers
offline instead.

## The shims

The shims export what the game's SDL and the player's Steam client library
export, so they were built on the player's Mac with clang. The app cannot ask
for clang, so the host writes them itself (`cs2metal shims`), before every
start: an update of the game or of Steam that changes either library no longer
needs a rebuild.

## Updates of the app

`ReleaseChecker` asks the GitHub API, anonymously, for the newest release of
the repository named in the app's `CS2MetalRepository` key (set by the
packaging script from the repository it builds), and compares versions as
semantic versioning does. A release carries `CS2Metal-<version>.dmg` for
people, `CS2Metal-<version>.zip` for the updater, and `SHA256SUMS`.
`SelfUpdater` installs one only if the archive matches its checksum, the app
inside has this app's identifier and the release's version, and, when this
app is signed by a developer team, the new one is signed by the same team. The
old app goes to the Trash.

## Signing

Without a Developer ID the app is signed ad hoc, and macOS asks people to
allow it once in System Settings, Privacy & Security. With a Developer ID (the
release workflow's secrets) the app is signed with the hardened runtime and
notarized; the hosts then need the entitlements in
`launcher/packaging/host.entitlements`: JIT and unsigned executable memory,
library validation off for Valve's client library and overlay, DYLD
environment variables for the overlay, and the microphone.

## Look

The app uses the system's own controls, colours, and appearance (light or
dark), in standard forms and a standard window. Its icon is Counter-Strike 2's
own, `launcher/artwork/game-icon.png`, drawn on the rounded square of a macOS
icon at build time (`make-artwork`): the app, the host (so the Dock shows it
while the game runs; the host ignores the game's `SDL_SetWindowIcon`, which
would put the bare bitmap there instead), the disk image, and the launcher's header all show it.
Carrying it is the owner's [decision](GAME_ICON_DECISION.md) of 29 November
2026.

## Languages

English is the default and the fallback; Portuguese (Brazil) is complete. The
tables are `launcher/Resources/<language>.lproj/Localizable.strings`; the
language can be chosen in the app apart from the system's. A test checks that
every key the code uses exists and that every language has every key with the
same format specifiers.

## Testing

- `cd launcher && swift test`: the library's tests (steamcmd's output, the key
  value formats, the Steam library file against `tools/steam_shortcuts.py`'s
  bytes, versions, checksums, the launch plan, the string tables).
- `"dist/CS2 Metal.app/Contents/MacOS/CS2Metal" --snapshot <dir>`: renders every
  screen in sample states, in both languages, to PNG files, off screen. CI
  keeps them with each release build.
- `CS2METAL_HOME=<dir>` points the app at another tree, such as a fake one for
  trying the setup without touching a real installation.
