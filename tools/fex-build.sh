#!/usr/bin/env bash
# Fetches FEX-Emu, ports its FEXCore library to macOS, and builds it for the
# native arm64 host (docs/NATIVE_ROUTE_DECISION.md).
#
#   tools/fex-build.sh [dir]        (default ~/cs2-metal/src/fex-native)
#
# FEX (MIT) is fetched at FEX_REV with the submodules FEXCore needs into
# <dir>/FEX. The macOS port is AArchX's (LGPL-2.1-or-later), fetched at
# AARCHX_REV and checked against its checksum: it makes code memory MAP_JIT
# with a write scope around every write, gives Linux-only calls their macOS
# forms, and leaves out FEX's 4 KiB guard pages, which 16 KiB host pages
# cannot hold. Then every patch in native/fex/*.patch, cs2metal's own, is
# applied in name order, and <dir>/patches-applied records each by its
# checksum. The CMake build goes to <dir>/build. Run again on an existing
# <dir>, it applies the patches added since and rebuilds; a patch that changed
# or went away cannot be taken out of the tree, so then delete <dir> to fetch
# again.
set -euo pipefail

FEX_REV=1c4f04b71a4d33091183fd7e1a2c09e6823d27fd
AARCHX_REV=d523cff9b9d4e5d62d5def12b547cef9678f6bbe
AARCHX_PATCH_SHA256=0d232addb9dd9b9b49066b9bcc229187aa2d9fa72b46246230d421c659572e84
SUBMODULES=(External/fmt External/xxhash External/unordered_dense External/range-v3 External/vixl External/zydis
            Source/Common/cpp-optparse)

root="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
dir="${1:-$HOME/cs2-metal/src/fex-native}"
mkdir -p "$dir"
dir="$(cd "$dir" && pwd)"

if [ ! -d "$dir/FEX/.git" ]; then
    patch="$dir/aarchx-fex-macos.patch"
    curl -fsSL -o "$patch" \
        "https://raw.githubusercontent.com/mont127/AArchX/$AARCHX_REV/tools/fex-macos.patch"
    echo "$AARCHX_PATCH_SHA256  $patch" | shasum -a 256 -c - > /dev/null || {
        echo "fex-build: the macOS port's patch does not match its checksum" >&2
        exit 1
    }
    git init -q "$dir/FEX"
    git -C "$dir/FEX" remote add origin https://github.com/FEX-Emu/FEX.git
    git -C "$dir/FEX" fetch -q --depth 1 origin "$FEX_REV"
    git -C "$dir/FEX" checkout -q FETCH_HEAD
    git -C "$dir/FEX" submodule update -q --init --depth 1 "${SUBMODULES[@]}"
    git -C "$dir/FEX" apply "$patch"
    : > "$dir/patches-applied"
fi

# cs2metal's own patches, each applied once. A tree fetched before the record
# existed carries none of them.
applied="$dir/patches-applied"
[ -f "$applied" ] || : > "$applied"
while read -r sum name; do
    [ -n "$name" ] || continue
    if [ "$(shasum -a 256 "$root/native/fex/$name" 2> /dev/null | cut -d' ' -f1)" != "$sum" ]; then
        echo "fex-build: $name changed or went away since $dir was patched: delete $dir to fetch again" >&2
        exit 1
    fi
done < "$applied"
for own in "$root"/native/fex/*.patch; do
    [ -f "$own" ] || continue
    name="$(basename "$own")"
    awk -v name="$name" '$2 == name { found = 1 } END { exit !found }' "$applied" && continue
    git -C "$dir/FEX" apply "$own"
    printf '%s  %s\n' "$(shasum -a 256 "$own" | cut -d' ' -f1)" "$name" >> "$applied"
    echo "fex-build: applied $name"
done

# FEX looks for fmt, xxhash, and its other External libraries on the system
# before it builds its own. With Homebrew's fmt 12 and xxhash installed it takes
# those: the frontend is then compiled against FEX's fmt headers but linked
# against another fmt, and the host needs Homebrew's dylibs at run time, which
# a player's Mac does not have. Each is turned off, so the submodules are used.
if [ ! -f "$dir/build/CMakeCache.txt" ]; then
    cmake -S "$dir/FEX" -B "$dir/build" -G Ninja -DCMAKE_BUILD_TYPE=Release -DTUNE_CPU=apple-m1 -DENABLE_LTO=OFF \
        -DBUILD_FEXCONFIG=OFF -DENABLE_JEMALLOC_GLIBC_ALLOC=OFF -DENABLE_FEX_ALLOCATOR=OFF \
        -DENABLE_OFFLINE_TELEMETRY=OFF -DBUILD_TESTING=OFF -DENABLE_CCACHE=OFF -DBUILD_THUNKS=OFF \
        -DCMAKE_DISABLE_FIND_PACKAGE_fmt=ON -DCMAKE_DISABLE_FIND_PACKAGE_xxhash=ON \
        -DCMAKE_DISABLE_FIND_PACKAGE_unordered_dense=ON -DCMAKE_DISABLE_FIND_PACKAGE_range-v3=ON \
        -DCMAKE_DISABLE_FIND_PACKAGE_Zydis=ON -DCMAKE_DISABLE_FIND_PACKAGE_Zycore=ON \
        -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ > /dev/null
fi
# Every library crates/cs2metal-fex/build.rs links: FEXCore takes FEXCore_Base
# and the External ones privately, which a static library does not build.
# Through CMake, so that a tree configured for another generator builds too.
cmake --build "$dir/build" --parallel "$(sysctl -n hw.ncpu)" \
    --target FEXCore FEXCore_Base JemallocDummy fmt xxhash softfloat_3e cephes_128bit > /dev/null
echo "fex-build: FEXCore is built in $dir/build"
