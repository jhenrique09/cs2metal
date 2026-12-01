#!/usr/bin/env bash
# Fetches Fossilize, Valve's recorder and replayer of Vulkan pipelines, at a
# pinned commit and builds the two pieces the shader cache uses
# (docs/SHADER_CACHE_DECISION.md):
#
#   - the capture layer, libVkLayer_fossilize.dylib with its manifest
#     VkLayer_fossilize.json: in the host's Vulkan loader, it records every
#     shader and pipeline the game creates into a database of its own;
#   - fossilize-replay, which creates those pipelines again without the game,
#     to fill Metal's shader cache before a match needs them.
#
#   tools/fossilize-build.sh [dir]        (default ~/cs2-metal/src/fossilize-pinned)
#
# Fossilize's own CMake build, which needs CMake, Ninja, and the Xcode command
# line tools. The patches in tools/fossilize/ are applied on top. The result is
# <dir>/lib, with the commit it was built from and Fossilize's licence beside
# it (FOSSILIZE_REV, LICENSE). Run again with that commit already built, it does
# nothing; delete <dir> to fetch and build again.
set -euo pipefail

FOSSILIZE_REV=556da9ff7d7616704dda515756219ab1dab693ec
# The oldest macOS it runs on: the driver's (tools/moltenvk-build.sh).
DEPLOYMENT_TARGET=12.0
# Bumped when tools/fossilize/*.patch changes, so that a build from the same
# commit with other patches is made again.
PATCH_LEVEL=1

dir="${1:-$HOME/cs2-metal/src/fossilize-pinned}"
mkdir -p "$dir"
dir="$(cd "$dir" && pwd)"
here="$(cd "$(dirname "$0")" && pwd)"
stamp="$FOSSILIZE_REV+$PATCH_LEVEL"

if [ -f "$dir/lib/libVkLayer_fossilize.dylib" ] && [ -f "$dir/lib/fossilize-replay" ] \
    && [ "$(cat "$dir/lib/FOSSILIZE_REV" 2> /dev/null)" = "$stamp" ]; then
    echo "fossilize-build: $stamp is already built in $dir/lib"
    exit 0
fi
for tool in cmake ninja git; do
    command -v "$tool" > /dev/null || {
        echo "fossilize-build: $tool not found (brew install cmake ninja)" >&2
        exit 1
    }
done

src="$dir/Fossilize"
if [ ! -d "$src/.git" ]; then
    git init -q "$src"
    git -C "$src" remote add origin https://github.com/ValveSoftware/Fossilize.git
fi
if [ "$(git -C "$src" rev-parse -q --verify HEAD 2> /dev/null)" != "$FOSSILIZE_REV" ]; then
    git -C "$src" fetch -q --depth 1 origin "$FOSSILIZE_REV"
    git -C "$src" checkout -q --force FETCH_HEAD
    rm -rf "$dir/build"
fi
git -C "$src" submodule -q update --init --recursive --depth 1
git -C "$src" checkout -q --force -- .
for patch in "$here"/fossilize/*.patch; do
    git -C "$src" apply "$patch" || {
        echo "fossilize-build: $(basename "$patch") does not apply to $FOSSILIZE_REV" >&2
        exit 1
    }
done

cmake -S "$src" -B "$dir/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    "-DCMAKE_OSX_ARCHITECTURES=arm64;x86_64" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
    -DFOSSILIZE_VULKAN_LAYER=ON -DFOSSILIZE_CLI=ON -DFOSSILIZE_TESTS=OFF \
    > "$dir/configure.log" 2>&1 || {
    tail -30 "$dir/configure.log" >&2
    echo "fossilize-build: CMake could not configure Fossilize; the whole log is $dir/configure.log" >&2
    exit 1
}
ninja -C "$dir/build" VkLayer_fossilize fossilize-replay fossilize-merge-db fossilize-list \
    > "$dir/build.log" 2>&1 || {
    tail -30 "$dir/build.log" >&2
    echo "fossilize-build: Fossilize did not build; the whole log is $dir/build.log" >&2
    exit 1
}

mkdir -p "$dir/lib"
built_layer="$(find "$dir/build" -name libVkLayer_fossilize.dylib -type f | head -1)"
for program in fossilize-replay fossilize-merge-db fossilize-list; do
    built="$(find "$dir/build" -name "$program" -type f -perm -u+x | head -1)"
    [ -n "$built" ] || { echo "fossilize-build: the build left no $program" >&2; exit 1; }
    strip -x -o "$dir/lib/$program.new" "$built"
    codesign --force --sign - "$dir/lib/$program.new" 2> /dev/null
    mv "$dir/lib/$program.new" "$dir/lib/$program"
done
[ -n "$built_layer" ] || { echo "fossilize-build: the build left no capture layer" >&2; exit 1; }
# Local symbols are not needed to run it. Stripping breaks the linker's
# signature, and arm64 loads no library without one: signed again, ad hoc.
strip -x -o "$dir/lib/libVkLayer_fossilize.dylib.new" "$built_layer"
codesign --force --sign - "$dir/lib/libVkLayer_fossilize.dylib.new" 2> /dev/null
mv "$dir/lib/libVkLayer_fossilize.dylib.new" "$dir/lib/libVkLayer_fossilize.dylib"
case "$(lipo -archs "$dir/lib/libVkLayer_fossilize.dylib")" in
    *arm64*x86_64* | *x86_64*arm64*) ;;
    *) echo "fossilize-build: the layer was not built for both arm64 and x86_64" >&2; exit 1 ;;
esac
# The manifest names the library beside it, so the directory can move.
sed -e 's|@FOSSILIZE_LAYER_PATH@|./libVkLayer_fossilize.dylib|' \
    "$src/layer/VkLayer_fossilize.json.in" > "$dir/lib/VkLayer_fossilize.json"
cp "$src/LICENSE" "$dir/lib/LICENSE"
printf '%s\n' "$stamp" > "$dir/lib/FOSSILIZE_REV"
echo "fossilize-build: Fossilize $stamp is built in $dir/lib ($(lipo -archs "$dir/lib/libVkLayer_fossilize.dylib"))"
