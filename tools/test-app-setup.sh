#!/usr/bin/env bash
# The end-to-end test of the app's setup, without downloading the game: runs
# `CS2Metal --headless-setup` against a fake data tree whose steamcmd is a
# script that reports progress as steamcmd does and writes a small fake game.
#
#   tools/test-app-setup.sh ["dist/CS2 Metal.app"]
#
# The fake game needs an SDL library for the shims: the test uses the one of
# the game installed in ~/cs2-metal, read only, or skips if there is none. The
# runtime's files are copied from there too, so nothing is downloaded.
# It needs Steam for macOS installed (the shims export what its client library
# exports). Nothing outside the temporary tree is written.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/tools/common.sh"
app="${1:-$root/dist/CS2 Metal.app}"
program="$app/Contents/MacOS/CS2Metal"
[ -x "$program" ] || fail "no app at $app: run tools/package-app.sh"
sdl="$game_dir/game/bin/linuxsteamrt64/libSDL3.so.0"
[ -f "$sdl" ] || { say "skipped: no game in $game_dir to borrow libSDL3.so.0 from"; exit 0; }
[ -f "$steam_client/steamclient.dylib" ] || { say "skipped: Steam for macOS is not set up"; exit 0; }

fake="$(mktemp -d)/cs2-metal"
trap 'rm -rf "$(dirname "$fake")"' EXIT
mkdir -p "$fake/data/steamcmd" "$fake/data/sniper/files/lib/x86_64-linux-gnu"
grep -v '^#' "$root/tools/runtime-libraries.txt" | while read -r soname; do
    if [ -n "$soname" ]; then
        cp -L "$runtime_dir/files/lib/x86_64-linux-gnu/$soname" "$fake/data/sniper/files/lib/x86_64-linux-gnu/"
    fi
done
mkdir -p "$fake/data/sniper/files/share/libthai"
cp "$runtime_dir/files/share/libthai/thbrk.tri" "$fake/data/sniper/files/share/libthai/"

# The fake steamcmd: the lines the app reads, in steamcmd's words.
cat > "$fake/data/steamcmd/steamcmd.sh" << 'FAKE'
#!/bin/bash
dir=""
while [ $# -gt 0 ]; do
    case "$1" in
        +force_install_dir) dir="$2"; shift ;;
        +app_info_print) echo '"730"'; echo '{ "depots" { "branches" { "public" { "buildid" "424242" } } } }' ;;
    esac
    shift
done
echo "[  0%] Checking for available updates..."
echo "[ 40%] Downloading update (400 of 1,000 KB)..."
echo "[----] Extracting package..."
echo "Loading Steam API...OK"
[ -n "$dir" ] || exit 0
total=61171234567
for p in 0 12 37 64 99; do
    printf ' Update state (0x61) downloading, progress: %d.00 (%d / %d)\r\n' "$p" $((total * p / 100)) "$total"
    sleep 0.3
done
printf ' Update state (0x81) verifying update, progress: 50.00 (1 / 2)\r\n'
mkdir -p "$dir/steamapps" "$dir/game/bin/linuxsteamrt64"
printf '"AppState"\n{\n\t"appid"\t\t"730"\n\t"buildid"\t\t"424242"\n}\n' > "$dir/steamapps/appmanifest_730.acf"
printf 'fake' > "$dir/game/bin/linuxsteamrt64/cs2"
cp "$CS2METAL_TEST_SDL" "$dir/game/bin/linuxsteamrt64/libSDL3.so.0"
echo "Success! App '730' fully installed."
FAKE
chmod +x "$fake/data/steamcmd/steamcmd.sh"

say "running the setup against $fake"
CS2METAL_HOME="$fake" CS2METAL_TEST_SDL="$sdl" "$program" --headless-setup
for file in data/baselines/cs2-linux.json data/shims/libSDL3.so.0 data/shims/libvulkan.so.1 data/shims/steamclient.so; do
    [ -s "$fake/$file" ] || fail "the setup did not leave $file"
done
say "passed: the setup downloaded, prepared, and recorded the fake game"
