#!/usr/bin/env bash
# Fetches MoltenVK at a pinned commit of its main branch and builds it, for
# both of the host's architectures (docs/MOLTENVK_BUILD_DECISION.md).
#
#   tools/moltenvk-build.sh [dir]        (default ~/cs2-metal/src/moltenvk-pinned)
#
# The Vulkan SDK's MoltenVK, release 1.4.2, draws the game without the colour
# of its textures; the commit pinned here draws it right. There is no release
# after 1.4.2, so the driver is built from source: MoltenVK's own CMake build,
# which needs CMake, Ninja, and the Xcode command line tools, not Xcode. Its
# dependencies are fetched by that build, at the revisions MoltenVK names,
# into <dir>/cpm.
#
# The patches in tools/moltenvk/ are applied on top. The result is
# <dir>/lib/libMoltenVK.dylib, with the commit and patch level it was built
# from and MoltenVK's licence beside it (MOLTENVK_REV, LICENSE). Run again with
# that build already made, it does nothing; delete <dir> to fetch and build
# again.
set -euo pipefail

MOLTENVK_REV=5189f8de86ec365860f63bf1da736815cfaea5cd
# The oldest macOS the driver runs on: MoltenVK's own, in its Xcode project.
DEPLOYMENT_TARGET=12.0
# Bumped when tools/moltenvk/*.patch changes, so that a build from the same
# commit with other patches is made again.
PATCH_LEVEL=2

dir="${1:-$HOME/cs2-metal/src/moltenvk-pinned}"
mkdir -p "$dir"
dir="$(cd "$dir" && pwd)"
lib="$dir/lib/libMoltenVK.dylib"
here="$(cd "$(dirname "$0")" && pwd)"
stamp="$MOLTENVK_REV+$PATCH_LEVEL"

if [ -f "$lib" ] && [ "$(cat "$dir/lib/MOLTENVK_REV" 2> /dev/null)" = "$stamp" ]; then
    echo "moltenvk-build: $stamp is already built in $dir/lib"
    exit 0
fi
for tool in cmake ninja git; do
    command -v "$tool" > /dev/null || {
        echo "moltenvk-build: $tool not found (brew install cmake ninja)" >&2
        exit 1
    }
done

if [ ! -d "$dir/MoltenVK/.git" ]; then
    git init -q "$dir/MoltenVK"
    git -C "$dir/MoltenVK" remote add origin https://github.com/KhronosGroup/MoltenVK.git
fi
if [ "$(git -C "$dir/MoltenVK" rev-parse -q --verify HEAD 2> /dev/null)" != "$MOLTENVK_REV" ]; then
    git -C "$dir/MoltenVK" fetch -q --depth 1 origin "$MOLTENVK_REV"
    git -C "$dir/MoltenVK" checkout -q --force FETCH_HEAD
    rm -rf "$dir/build"
fi
git -C "$dir/MoltenVK" checkout -q --force -- .
for patch in "$here"/moltenvk/*.patch; do
    git -C "$dir/MoltenVK" apply "$patch" || {
        echo "moltenvk-build: $(basename "$patch") does not apply to $MOLTENVK_REV" >&2
        exit 1
    }
done

# The driver logs its errors only. At the level of warnings it says one thing
# hundreds of times a minute in a match, that Metal cannot disable primitive
# restart, which is most of a session's log and nothing to act on.
# MVK_CONFIG_LOG_LEVEL in the environment still raises the level
# (CS2METAL_SHADER_TRACE does).
CPM_SOURCE_CACHE="$dir/cpm" cmake -S "$dir/MoltenVK" -B "$dir/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    "-DCMAKE_OSX_ARCHITECTURES=arm64;x86_64" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
    -DMVK_CONFIG_LOG_LEVEL=error \
    -DMOLTEN_VK_WITH_CCACHE=OFF > "$dir/configure.log" 2>&1 || {
    tail -30 "$dir/configure.log" >&2
    echo "moltenvk-build: CMake could not configure MoltenVK; the whole log is $dir/configure.log" >&2
    exit 1
}
ninja -C "$dir/build" MoltenVK > "$dir/build.log" 2>&1 || {
    tail -30 "$dir/build.log" >&2
    echo "moltenvk-build: MoltenVK did not build; the whole log is $dir/build.log" >&2
    exit 1
}

built="$dir/build/MoltenVK/libMoltenVK.dylib"
[ -f "$built" ] || {
    echo "moltenvk-build: the build left no libMoltenVK.dylib" >&2
    exit 1
}
case "$(lipo -archs "$built")" in
    *arm64*x86_64* | *x86_64*arm64*) ;;
    *)
        echo "moltenvk-build: the driver was not built for both arm64 and x86_64" >&2
        exit 1
        ;;
esac
mkdir -p "$dir/lib"
# Local symbols are not needed to run it. Stripping them breaks the signature
# the linker made, and arm64 loads no library without one: signed again, ad hoc.
strip -x -o "$lib.new" "$built"
codesign --force --sign - "$lib.new" 2> /dev/null
mv "$lib.new" "$lib"
cp "$dir/MoltenVK/LICENSE" "$dir/lib/LICENSE"
printf '%s\n' "$stamp" > "$dir/lib/MOLTENVK_REV"
echo "moltenvk-build: MoltenVK $stamp is built in $dir/lib ($(lipo -archs "$lib"))"
