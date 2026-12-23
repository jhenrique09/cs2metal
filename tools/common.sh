# Shared by cs2metal's scripts: where things live, and a few helpers. Sourced.
#
# Everything outside the checkout lives under one directory, ~/cs2-metal:
#
#   bin/    the host program (inside "Counter-Strike 2.app"), the guest's C
#           library and shims, and these scripts
#   data/   steamcmd, the game, what the game writes, the C++ runtime, the baseline
#   logs/   one log per session
#   src/    what is fetched and built from source: FEXCore, MoltenVK, Fossilize
#
# CS2METAL_HOME moves it, for tests; nothing else should need to.

CS2METAL_HOME="${CS2METAL_HOME:-$HOME/cs2-metal}"
bin_dir="$CS2METAL_HOME/bin"
data_dir="$CS2METAL_HOME/data"
logs_dir="$CS2METAL_HOME/logs"

# The host program lives in an application bundle, whose Info.plist is what
# tells macOS that it is a game (host-bundle.sh).
host_app="$bin_dir/Counter-Strike 2.app"
host_bin="$host_app/Contents/MacOS/cs2"
guest_dir="$bin_dir/guest"
game_dir="$data_dir/cs2-linux"
overlay_dir="$data_dir/cs2-linux.overlay"
runtime_dir="$data_dir/sniper"
steamcmd_dir="$data_dir/steamcmd"
baseline="$data_dir/baselines/cs2-linux.json"

# The Vulkan driver is MoltenVK at the commit tools/moltenvk-build.sh pins, not
# the Vulkan SDK's release (docs/MOLTENVK_BUILD_DECISION.md): built in
# moltenvk_dir, installed in driver_dir with a manifest for the Vulkan loader.
moltenvk_dir="${CS2METAL_MOLTENVK_DIR:-$CS2METAL_HOME/src/moltenvk-pinned}"
driver_dir="$bin_dir/vulkan"
driver_manifest="$driver_dir/MoltenVK_icd.json"

# Fossilize records the game's pipelines and replays them into Metal's shader
# cache before a match (docs/SHADER_CACHE_DECISION.md). tools/fossilize-build.sh
# builds it in fossilize_dir; tools/host-bundle.sh puts it into the host's
# bundle. The record is pipelines_dir.
fossilize_dir="$CS2METAL_HOME/src/fossilize-pinned"
pipelines_dir="$data_dir/pipelines"

# The host keeps FEXCore's translations of the game's code from one run to the
# next (docs/TRANSLATION_CACHE_DECISION.md), in a directory of its build here.
translations_dir="$data_dir/translations"

# Counter-Strike 2's Steam app.
app_id=730
# steamcmd signs in anonymously by default: the anonymous account holds a licence
# for the app. CS2METAL_STEAM_LOGIN names an account instead; steamcmd then asks
# for its password itself, and no script here sees it.
steam_login="${CS2METAL_STEAM_LOGIN:-anonymous}"

steam_client="$HOME/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS"
steam_userdata="$HOME/Library/Application Support/Steam/userdata"

say() { printf 'cs2metal: %s\n' "$*"; }
fail() {
    printf 'cs2metal: %s\n' "$*" >&2
    exit 1
}

# Runs a command and keeps what it writes to itself unless it fails: then the
# command, its status, and its output go to standard error, and the status is
# returned.
quietly() {
    local output status=0
    output="$("$@" 2>&1)" || status=$?
    [ "$status" -ne 0 ] || return 0
    printf 'cs2metal: failed with status %s: %s\n' "$status" "$*" >&2
    [ -z "$output" ] || printf '%s\n' "$output" >&2
    return "$status"
}

steam_running() { pgrep -f "Steam.AppBundle/Steam/Contents/MacOS/steam_osx" > /dev/null; }
# A game is a host running `run`: other uses of the program (`exec`, `baseline`,
# `inspect`) are not, and a stuck one of those must not keep the game from starting.
game_running() { pgrep -f "/(cs2|cs2metal) run --game-dir" > /dev/null; }

# Converts the game's own icon, a 512-pixel bitmap in the installation, into
# the .icns file named, in the sizes one holds. Nothing of Valve's is shipped
# with cs2metal: the icon is made on this Mac from the owner's copy. Fails,
# having made nothing, where the bitmap is not there.
make_icon() {
    local out="$1" bitmap="$game_dir/game/csgo/resource/game-icon.bmp" set_dir size double
    [ -f "$bitmap" ] || return 1
    set_dir="$(mktemp -d)/icon.iconset"
    mkdir -p "$set_dir"
    for size in 16 32 128 256 512; do
        sips -s format png -z "$size" "$size" "$bitmap" --out "$set_dir/icon_${size}x${size}.png" > /dev/null
    done
    for size in 16 128 256; do
        double=$((size * 2))
        cp "$set_dir/icon_${double}x${double}.png" "$set_dir/icon_${size}x${size}@2x.png"
    done
    iconutil -c icns "$set_dir" -o "$out"
    rm -rf "$(dirname "$set_dir")"
}

# The newest Vulkan SDK's macOS directory, or nothing.
vulkan_sdk() {
    if [ -n "${VULKAN_SDK:-}" ]; then
        echo "$VULKAN_SDK"
    else
        ls -d "$HOME"/VulkanSDK/*/macOS 2> /dev/null | sort -V | tail -1
    fi
}

# Writes, on standard output, the Vulkan loader's manifest of the MoltenVK at
# the path given. A path with a slash that is not absolute is taken from the
# manifest's own directory, which lets a driver move with its manifest.
driver_manifest_for() {
    cat << JSON
{
    "file_format_version": "1.0.0",
    "ICD": {
        "library_path": "$1",
        "api_version": "1.4.0",
        "is_portability_driver": true
    }
}
JSON
}

# What the build script at "$1", tools/moltenvk-build.sh, records beside the
# driver it builds: the commit it pins and the level of its patches.
pinned_driver() {
    local commit level
    commit="$(sed -n 's/^MOLTENVK_REV=//p' "$1")"
    level="$(sed -n 's/^PATCH_LEVEL=//p' "$1")"
    [ -n "$commit" ] && [ -n "$level" ] || return 1
    printf '%s+%s\n' "$commit" "$level"
}

# Whether the driver built in moltenvk_dir is the one the build script at "$1"
# pins. One built before tools/moltenvk/ last changed is not, and the build
# script would make it again.
driver_is_pinned() {
    local pinned
    pinned="$(pinned_driver "$1")" || return 1
    [ "$(cat "$moltenvk_dir/lib/MOLTENVK_REV" 2> /dev/null)" = "$pinned" ]
}

# Installs the driver tools/moltenvk-build.sh built, with its manifest and the
# commit it was built from. The library is written beside its place and
# renamed, so a running game keeps the one it loaded. Fails, having installed
# nothing, where the driver is not built.
install_driver() {
    local built="$moltenvk_dir/lib"
    [ -f "$built/libMoltenVK.dylib" ] && [ -f "$built/MOLTENVK_REV" ] || return 1
    mkdir -p "$driver_dir"
    cp "$built/libMoltenVK.dylib" "$driver_dir/libMoltenVK.dylib.new"
    mv "$driver_dir/libMoltenVK.dylib.new" "$driver_dir/libMoltenVK.dylib"
    cp "$built/MOLTENVK_REV" "$driver_dir/MOLTENVK_REV"
    driver_manifest_for ./libMoltenVK.dylib > "$driver_manifest"
}

# Names the installed driver to the Vulkan loader, in the environment the host
# starts in, unless the environment names drivers already. Fails where there
# is neither: the host would then fall back on the Vulkan SDK's MoltenVK, which
# draws the game without the colour of its textures.
use_installed_driver() {
    if [ -n "${VK_DRIVER_FILES:-}" ] || [ -n "${VK_ICD_FILENAMES:-}" ]; then
        return 0
    fi
    [ -f "$driver_manifest" ] && [ -f "$driver_dir/libMoltenVK.dylib" ] || return 1
    export VK_DRIVER_FILES="$driver_manifest"
}

# The shader cache (docs/SHADER_CACHE_DECISION.md), for the host program at $1.
# The game records every pipeline it creates, through Fossilize's capture layer
# in the host's bundle. Before it starts, the record is replayed into Metal's
# shader cache whenever that cannot be trusted (another driver, another macOS,
# an emptied cache), so that a first match does not stop for minutes of
# compiling; otherwise this takes a moment. Ctrl-C skips the replay, and a
# failed one is said and does not keep the game from starting. A host bundle
# without Fossilize, or CS2METAL_NO_PIPELINE_RECORD=1, leaves all of it out.
use_shader_cache() {
    local macos contents layer loader status=0
    macos="$(dirname "$1")"
    contents="$(dirname "$macos")"
    layer="$contents/Resources/vulkan/explicit_layer.d"
    [ "${CS2METAL_NO_PIPELINE_RECORD:-0}" != 1 ] || return 0
    [ -f "$layer/VkLayer_fossilize.json" ] && [ -x "$macos/fossilize-replay" ] || return 0
    export CS2METAL_PIPELINE_LAYER="$layer" CS2METAL_PIPELINE_CACHE="$pipelines_dir"
    loader="${CS2METAL_VULKAN_LOADER:-$(vulkan_sdk)/lib/libvulkan.1.dylib}"
    mkdir -p "$logs_dir"
    trap 'echo; say "preparing shaders skipped; the first match on a map may stutter"' INT
    # The host's status, with or without pipefail, and without set -e ending here.
    {
        "$1" shaders prepare --record "$pipelines_dir" --loader "$loader" 2>> "$logs_dir/shaders.log" |
            awk '$1 == "progress" && $3 > 0 {
                     printf "\rcs2metal: preparing shaders, %d of %d (Ctrl-C skips) ", $2, $3; fflush(); shown = 1 }
                 END { if (shown) print "" }'
        status="${PIPESTATUS[0]}"
    } || true
    trap - INT
    [ "$status" = 0 ] || say "shaders were not prepared (status $status; see $logs_dir/shaders.log)"
    return 0
}

# Runs steamcmd from its own directory, without a terminal to read from.
steamcmd() { (cd "$steamcmd_dir" && ./steamcmd.sh "$@" < /dev/null); }

# The build of the game that is installed, from steamcmd's own record.
installed_build() {
    sed -n 's/.*"buildid"[[:space:]]*"\([0-9]*\)".*/\1/p' \
        "$game_dir/steamapps/appmanifest_$app_id.acf" 2> /dev/null | head -1
}

# The build Steam offers on the public branch, or nothing if Steam cannot be asked.
offered_build() {
    steamcmd +login anonymous +app_info_update 1 +app_info_print "$app_id" +quit 2> /dev/null |
        awk '/"branches"/ { b = 1 } b && /"public"/ { p = 1 }
             p && /"buildid"/ { gsub(/[^0-9]/, "", $2); print $2; exit }'
}

# Downloads the game, or brings it up to date, and checks every file.
download_game() {
    steamcmd +@sSteamCmdForcePlatformType linux +force_install_dir "$game_dir" \
        +login "$steam_login" +app_update "$app_id" validate +quit
}
