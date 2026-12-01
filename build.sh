#!/usr/bin/env bash
# Builds everything on this Mac and installs it under ~/cs2-metal/bin.
#
#   ./build.sh                build what is missing or changed, then install
#   ./build.sh --host-only    only the host program; keep the installed guest library
#                             and Vulkan driver
#   ./build.sh --force-guest  build the guest's C library from source again
#
# Five things are built:
#
# 1. The host program, cs2metal: an x86-64 macOS binary that runs under Rosetta 2.
#    Built with cargo, and installed as MacOS/cs2 inside an application bundle,
#    "~/cs2-metal/bin/Counter-Strike 2.app", whose Info.plist tells macOS that
#    it is a game (tools/host-bundle.sh), with the game's own icon if the game
#    is downloaded.
#
# 2. The guest's C library: Debian's glibc 2.31 with cs2metal's patch
#    (guest/glibc/patch_glibc.py). Its six libraries have tracked checksums,
#    guest/glibc/SHA256SUMS, and nothing is installed that does not match them.
#    They are taken from the first of these that has them:
#
#    - target/guest-glibc, where an earlier build left them;
#    - CS2METAL_GLIBC_FROM=<directory>, six libraries built somewhere else;
#    - a build from source (tools/guest-glibc.sh). glibc builds only with GCC and
#      GNU binutils for Linux, so this is the one step that needs a Linux
#      container: Docker on this Mac (Docker Desktop or OrbStack), or the x86-64
#      Linux host named by CS2METAL_BUILD_HOST. It takes about twelve minutes on
#      an M1 Max, once.
#
# 3. The shim libraries the game is served in place of its SDL, the Vulkan
#    loader, and the Steam client library: written by the host program itself
#    (`cs2metal shims`), in a moment, for the functions the game's own SDL and
#    this Mac's Steam client export, into the installed guest library's shims/.
#    No compiler is involved. Without the game or Steam yet, they are skipped
#    here; run.sh writes them again before every start anyway, so an update of
#    either never needs a build.
#
# 4. The Vulkan driver: MoltenVK at a pinned commit of its main branch
#    (tools/moltenvk-build.sh, docs/MOLTENVK_BUILD_DECISION.md), because the
#    Vulkan SDK's release draws the game without the colour of its textures.
#    It takes a few minutes, once, and is installed in ~/cs2-metal/bin/vulkan.
#
# 5. Fossilize, Valve's recorder and replayer of Vulkan pipelines, at a pinned
#    commit (tools/fossilize-build.sh, docs/SHADER_CACHE_DECISION.md): the game
#    records the pipelines it creates, and run.sh replays the record into
#    Metal's shader cache whenever another driver or macOS left it untrusted. A
#    minute, once; installed into the host's bundle.
#
# Needs: the Xcode command line tools and rustup (for the host program), and
# CMake and Ninja (for the Vulkan driver and Fossilize).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
. "$here/tools/common.sh"
cd "$here"

host_only=0
force_guest=0
for arg in "$@"; do
    case "$arg" in
        --host-only) host_only=1 ;;
        --force-guest) force_guest=1 ;;
        *) fail "unknown option $arg (see the top of build.sh)" ;;
    esac
done

command -v cargo > /dev/null || fail "cargo not found: install rustup from https://rustup.rs"
target=x86_64-apple-darwin
rustup target list --installed 2> /dev/null | grep -qx "$target" || {
    say "adding the Rust target $target"
    rustup target add "$target"
}

say "building the host program"
cargo build --release --target "$target" -p cs2metal --locked

built="target/guest-glibc"
libraries="ld-linux-x86-64.so.2 libc.so.6 libdl.so.2 libm.so.6 libpthread.so.0 librt.so.1"

# Whether the six libraries in a directory are the ones the repository names.
matches() { (cd "$1" 2> /dev/null && shasum -a 256 -c --quiet "$here/guest/glibc/SHA256SUMS" > /dev/null 2>&1); }

guest_library() {
    if [ "$force_guest" = 0 ] && matches "$built"; then
        say "the guest's C library is built and matches its checksums"
    elif [ "$force_guest" = 0 ] && [ -n "${CS2METAL_GLIBC_FROM:-}" ]; then
        matches "$CS2METAL_GLIBC_FROM" ||
            fail "the libraries in $CS2METAL_GLIBC_FROM do not match guest/glibc/SHA256SUMS"
        say "taking the guest's C library from $CS2METAL_GLIBC_FROM"
        rm -rf "$built" && mkdir -p "$built"
        for library in $libraries; do cp "$CS2METAL_GLIBC_FROM/$library" "$built/"; done
    elif [ -n "${CS2METAL_BUILD_HOST:-}" ] || docker info > /dev/null 2>&1; then
        say "building the guest's C library from source (about twelve minutes in Docker)"
        tools/guest-glibc.sh
    else
        cat >&2 << TEXT
cs2metal: the guest's C library is not built, and this Mac cannot build it as it
cs2metal: is: glibc needs a Linux compiler. Do one of these, then run ./build.sh again:
cs2metal:   - start Docker (OrbStack or Docker Desktop);
cs2metal:   - set CS2METAL_BUILD_HOST=<ssh destination> to an x86-64 Linux host with Docker;
cs2metal:   - set CS2METAL_GLIBC_FROM=<directory> to the six libraries built on another
cs2metal:     machine (its target/guest-glibc); they are checked against the checksums.
TEXT
        exit 1
    fi
}

if [ "$host_only" = 1 ]; then
    [ -f "$guest_dir/libc.so.6" ] || fail "no guest library installed yet: run ./build.sh without --host-only"
else
    guest_library
fi

if [ "$host_only" = 1 ]; then
    [ -f "$driver_manifest" ] || fail "no Vulkan driver installed yet: run ./build.sh without --host-only"
else
    say "building the Vulkan driver (MoltenVK at a pinned commit; a few minutes the first time)"
    tools/moltenvk-build.sh "$moltenvk_dir"
    say "building Fossilize, for the shader cache (a minute the first time)"
    tools/fossilize-build.sh "$fossilize_dir"
fi
# The host's bundle gets the replayer and the capture layer when they are built.
if [ -f "$fossilize_dir/lib/libVkLayer_fossilize.dylib" ]; then
    export CS2METAL_FOSSILIZE_DIR="$fossilize_dir/lib"
fi

say "installing to $bin_dir"
mkdir -p "$bin_dir" "$data_dir" "$logs_dir"
# The program is written beside its place and renamed, so a running game keeps
# the program it started.
tools/host-bundle.sh "$host_app" "target/$target/release/cs2metal" \
    "$(git rev-parse --short HEAD 2> /dev/null || echo 0)"
make_icon "$host_app/Contents/Resources/icon.icns" || true
# Before 27 November 2026 the program lay in bin/ itself. Two copies would be two
# programs to start by mistake, and Metal keeps its compiled shaders by program.
rm -f "$bin_dir/cs2metal"
# Before 1 December 2026 the bundle was cs2metal.app, which the Dock showed as
# "cs2metal". The identifier stays, so Metal files its shader cache in the same
# place, though the first start from the new path may compile shaders again.
rm -rf "$bin_dir/cs2metal.app"
if [ "$host_only" = 0 ]; then
    rm -rf "$guest_dir.new"
    cp -R "$built" "$guest_dir.new"
    # What tools/guest-shims.sh left there before the host wrote the shims.
    rm -rf "$guest_dir.new/shims" "$guest_dir.new/SDL_EXPORTS"
    rm -rf "$guest_dir"
    mv "$guest_dir.new" "$guest_dir"
fi
if [ "$host_only" = 0 ]; then
    install_driver || fail "the Vulkan driver is not in $moltenvk_dir/lib: tools/moltenvk-build.sh did not build it"
fi
if [ -f "$game_dir/game/bin/linuxsteamrt64/libSDL3.so.0" ] && [ -f "$steam_client/steamclient.dylib" ]; then
    say "writing the shims"
    "$host_bin" shims --game-dir "$game_dir" --out "$guest_dir/shims"
else
    say "the game or Steam for macOS is not installed yet: run.sh writes the shims before the first start"
fi
for script in run.sh run-offline.sh create-shortcut.sh tools/common.sh tools/low-preset.sh \
    tools/host-bundle.sh tools/steam_shortcuts.py; do
    install -m 755 "$script" "$bin_dir/$(basename "$script")"
done
git rev-parse --short HEAD > "$bin_dir/VERSION" 2> /dev/null || true

say "built and installed; start the game with $bin_dir/run.sh"
