#!/usr/bin/env bash
# Starts Counter-Strike 2 through cs2metal: checks for a game update, applies it
# if there is one, and starts the game. Quit from the game's menu, or press
# Ctrl-C here; either way the game shuts itself down.
#
#   run.sh                 start the game, online
#   run.sh +map de_dust2   extra arguments go to the engine
#   run.sh -offline        start with -insecure: bots and unsecured servers only
#   run.sh -native         start the native arm64 host of this checkout, with no
#                          Rosetta; always offline (docs/NATIVE_HOST.md)
#
# Online is the default, by the owner's decision of 27 November 2026
# (docs/ONLINE_DEFAULT_DECISION.md): the game starts as Steam starts it, and can
# join servers secured by Valve Anti-Cheat. Valve does not support this host and
# how Valve Anti-Cheat treats it is unknown, so that is at your own risk: play
# online only with an account you can afford to lose. -offline passes -insecure
# to the engine, which keeps the game off those servers. Automated contributors
# always pass -offline. The option is this script's own and does not reach the
# engine; -online is accepted and changes nothing.
#
# Before the game starts:
#
# - Steam. If Steam for macOS is not running it is opened, and given half a
#   minute to sign in with the account it remembers. If it asks for a password
#   instead, sign in and start the game again.
# - Updates. steamcmd is asked, anonymously, which build Steam offers. If it is
#   not the installed one, steamcmd downloads it, and every game file is hashed
#   again into the integrity baseline.
# - Shims. The libraries the game is served in place of its SDL, the Vulkan
#   loader, and the Steam client library are written again, in a moment, for the
#   functions the installed game's SDL and Steam client export (`cs2metal
#   shims`), so an update of either needs no build.
# - The first launch starts from the game's own low video preset, with CMAA2
#   anti-aliasing on (low-preset.sh),
#   because what the game picks for hardware it does not know can be heavy for
#   this host. The installation is then marked, in data/first-launch, and no later
#   launch touches the video settings.
# - The Steam overlay (Shift+Tab, and the pages the game opens in Steam's browser)
#   is Steam's own: the macOS client's overlay renderer is inserted into the host
#   process, as Steam does for a game it starts.
# - The opening movie is left out, at the owner's request: under this host it
#   stands still on single frames while the menu loads behind it. The game
#   ignores -novid, so the host gives it half a second of black in its place.
# - -nojoy is passed, at the owner's request; no effect of it was seen.
#
# Environment:
#   CS2METAL_STEAM_WAIT=<seconds>    how long to give Steam to sign in when this
#                                    script had to open it (default 30)
#   CS2METAL_NO_UPDATE=1             do not ask Steam for updates
#   CS2METAL_STEAM_LOGIN=<account>   update as that Steam account, not anonymously
#   CS2METAL_KEEP_VIDEO_SETTINGS=1   leave the video settings alone at the first launch too
#   CS2METAL_NO_OVERLAY=1            start without the Steam overlay
#   CS2METAL_KEEP_INTRO=1            play the opening movie
#   CS2METAL_SHADER_TRACE=1          time the compiling of shaders and pipelines: MoltenVK
#                                    reports each step's count and time every 3000 frames
#   CS2METAL_THREAD_TRACE=1          every ten seconds, the busiest threads by name
#   CS2METAL_NO_PIPELINE_RECORD=1    neither record the game's pipelines nor prepare
#                                    Metal's shader cache from them (docs/SHADER_CACHE_DECISION.md)
#   CS2METAL_ASYNC_PIPELINES=0       wait for each new pipeline Metal compiles, rather than
#                                    leave its draws out until it is ready (docs/ASYNC_PIPELINES_DECISION.md)
#   CS2METAL_TRANSLATIONS=<dir>      with -native, keep the translations of the game's code there
#                                    instead of in ~/cs2-metal/data/translations; set to nothing,
#                                    keep none
#                                    (docs/TRANSLATION_CACHE_DECISION.md)
#   CS2METAL_*                       diagnostics, passed through (e.g. CS2METAL_SDL_TRACE=1)
#   VK_DRIVER_FILES=<manifest>       another Vulkan driver than the installed MoltenVK
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
# In the checkout the helpers are in tools/; installed, they sit beside this script.
if [ -f "$here/tools/common.sh" ]; then helpers="$here/tools"; else helpers="$here"; fi
. "$helpers/common.sh"

online=1
native=0
engine_args=()
for arg in "$@"; do
    case "$arg" in
        -offline) online=0 ;;
        -online) online=1 ;;
        -native) native=1 ;;
        *) engine_args+=("$arg") ;;
    esac
done

# The native arm64 host is the checkout's own build, not an installed one, with
# the checkout's guest library. It is experimental: it always starts offline,
# whatever else is asked, and without the Steam overlay, which is inserted into
# the Rosetta host only.
if [ "$native" = 1 ]; then
    [ -f "$here/Cargo.toml" ] || fail "-native starts the checkout's build: run it from the checkout"
    built="$here/target/release/cs2metal"
    guest_dir="$here/target/guest-glibc"
    [ -x "$built" ] && file "$built" | grep -q arm64 ||
        fail "the native host is not built: run tools/fex-build.sh, then cargo build --release -p cs2metal"
    # In a bundle of its own, so that macOS offers it Game Mode and Metal keeps
    # its shader cache apart from every other program's (host-bundle.sh).
    native_app="$here/target/release/native/Counter-Strike 2.app"
    host_bin="$native_app/Contents/MacOS/cs2"
    if [ ! -x "$host_bin" ] || [ "$built" -nt "$host_bin" ]; then
        "$helpers/host-bundle.sh" "$native_app" "$built" native local.cs2metal.native
    fi
    [ -f "$guest_dir/ld-linux-x86-64.so.2" ] || fail "the guest's C library is not in $guest_dir: run ./build.sh"
    online=0
    export CS2METAL_NO_OVERLAY=1
    say "starting the native arm64 host, without Rosetta"
fi

[ -x "$host_bin" ] || fail "cs2metal is not installed in $bin_dir: run ./install.sh, or ./build.sh, in the checkout"
# The Vulkan driver build.sh installed: MoltenVK at a pinned commit, not the
# Vulkan SDK's release, which draws the game without the colour of its textures
# (docs/MOLTENVK_BUILD_DECISION.md). VK_DRIVER_FILES in the environment names
# another.
use_installed_driver || fail "the Vulkan driver is not installed in $driver_dir: run ./build.sh in the checkout"
[ -d "$game_dir/game" ] || fail "the game is not in $game_dir: run ./install.sh in the checkout"
game_running && fail "the game is already running; quit it first"

# The game talks to Steam for macOS, which must be running and signed in. If it
# is not running it is opened here, as its icon would open it, and given time to
# sign in; nothing here signs in or sees how Steam does. No sign of "signed in"
# is read from Steam's files, so the wait is a fixed one.
if ! steam_running; then
    say "Steam for macOS is not running; opening it"
    open -a Steam || fail "could not open Steam: install Steam for macOS and sign in once"
    waited=0
    until steam_running; do
        [ "$waited" -lt 120 ] || fail "Steam did not start in two minutes; start it, sign in, and run this again"
        sleep 1
        waited=$((waited + 1))
    done
    settle="${CS2METAL_STEAM_WAIT:-30}"
    say "waiting $settle seconds for Steam to sign in"
    sleep "$settle"
fi

update_game() {
    [ "${CS2METAL_NO_UPDATE:-0}" = 1 ] && return 0
    [ -x "$steamcmd_dir/steamcmd.sh" ] || {
        say "steamcmd is not installed; not checking for updates"
        return 0
    }
    local have want
    have="$(installed_build)"
    want="$(offered_build || true)"
    if [ -z "$want" ]; then
        say "could not ask Steam for updates; starting build ${have:-unknown}"
        return 0
    fi
    if [ "$have" = "$want" ]; then
        say "the game is up to date (build $have)"
        return 0
    fi
    say "updating the game from build ${have:-unknown} to $want"
    download_game || fail "steamcmd could not update the game"
    say "recording the integrity baseline of build $(installed_build)"
    "$host_bin" baseline record "$game_dir" --output "$baseline" --force
}
update_game

# The shims, for the game and the Steam client as they are now.
if ! shims_said="$("$host_bin" shims --game-dir "$game_dir" --out "$guest_dir/shims" 2>&1)"; then
    printf '%s\n' "$shims_said" >&2
    fail "could not write the shims for this game and this Steam client"
fi

if [ "$online" = 1 ]; then
    mode=()
    say "starting online: VAC-secured servers are reachable, at your own risk."
    say "For bots and unsecured servers only, start with -offline."
else
    mode=(-insecure)
    say "starting offline (-insecure)"
fi

# The graphics device's vendor and device ids, in decimal, as the Vulkan SDK's
# vulkaninfo reports them for the driver the game will use; nothing if the SDK
# is not found.
device_ids() {
    local sdk ids
    sdk="$(vulkan_sdk)"
    [ -x "$sdk/bin/vulkaninfo" ] || return 0
    ids="$("$sdk/bin/vulkaninfo" --summary 2> /dev/null |
        awk '$1 == "vendorID" && !v { v = $3 } $1 == "deviceID" && !d { d = $3 } END { print v, d }')"
    # shellcheck disable=SC2086
    case "$ids" in
        0x*\ 0x*) printf '%d %d\n' $ids ;;
    esac
}

first_launch="$data_dir/first-launch"
if [ ! -e "$first_launch" ]; then
    say "first launch: the screen stays black for a few minutes while the game's"
    say "shaders are compiled for Metal, once. It is not stuck; let it finish."
    preset=0
    if [ "${CS2METAL_KEEP_VIDEO_SETTINGS:-0}" != 1 ]; then
        say "first launch: starting from the game's low video preset"
        # shellcheck disable=SC2046
        "$helpers/low-preset.sh" "$steam_userdata" $(device_ids) || preset=$?
    fi
    # Status 3: there was no settings file to change and none could be made; the
    # game makes one in this launch, and the next launch sets the preset in it.
    if [ "$preset" != 3 ]; then
        date > "$first_launch"
    fi
fi

# The overlay renderer finds its game by these, which the Steam bridge would set
# only once the game has declared its app.
overlay="$steam_client/gameoverlayrenderer.dylib"
if [ "${CS2METAL_NO_OVERLAY:-0}" != 1 ] && [ -f "$overlay" ]; then
    export DYLD_INSERT_LIBRARIES="$overlay"
    export SteamAppId="$app_id" SteamGameId="$app_id"
fi

if [ "${CS2METAL_KEEP_INTRO:-0}" != 1 ]; then
    export CS2METAL_NO_INTRO=1
fi

mkdir -p "$logs_dir"

# The shader cache: the game records its pipelines, and Metal's shader cache is
# prepared from the record when it cannot be trusted (common.sh).
use_shader_cache "$host_bin"

# The native host keeps its translations of the game's code from one run to
# the next (docs/TRANSLATION_CACHE_DECISION.md); the Rosetta host has none. A
# value in the environment stands, an empty one too: the host keeps none then.
export CS2METAL_TRANSLATIONS="${CS2METAL_TRANSLATIONS-$translations_dir}"

log="$logs_dir/cs2-$(date +%Y%m%d-%H%M%S).log"
say "log at $log"

# The engine starts its console log again at every start (-condebug). The one
# the last session left is kept beside the launcher's logs, named by when that
# session ended: what the game said in a match is otherwise gone by the time
# anybody asks.
console="$overlay_dir/game/csgo/console.log"
if [ -f "$console" ]; then
    kept="$logs_dir/console-$(stat -f %Sm -t %Y%m%d-%H%M%S "$console").log"
    [ -e "$kept" ] || cp -p "$console" "$kept" 2> /dev/null || true
fi

# The ${name[@]+...} form keeps an empty array from tripping `set -u` in bash 3.2.
exec "$host_bin" run \
    --game-dir "$game_dir" \
    --runtime-dir "$runtime_dir/files" \
    --glibc "$guest_dir" \
    --baseline "$baseline" \
    --overlay-dir "$overlay_dir" \
    -- ${mode[@]+"${mode[@]}"} -condebug -nojoy ${engine_args[@]+"${engine_args[@]}"} > "$log" 2>&1
