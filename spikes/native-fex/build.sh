#!/usr/bin/env bash
# Builds the spike's harness and its guest program. FEXCore must have been built
# first by tools/fex-build.sh into $FEX_DIR (default ~/cs2-metal/src/fex-native).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="${1:-$here/../../target/spikes/native-fex}"
mkdir -p "$out"
F="${FEX_DIR:-$HOME/cs2-metal/src/fex-native}"
FX="$F/FEX"; B="$F/build"
clang++ -arch arm64 -std=c++20 -O2 -g -Wall -Wno-unused-parameter \
    -I"$FX/FEXCore/include" -I"$B/include" -I"$FX/External/fmt/include" \
    -I"$FX/External/unordered_dense/include" -DARCHITECTURE_arm64=1 -DJIT_ARM64 \
    -DFEX_DISABLE_TELEMETRY=1 -DFEXCORE_HAS_PRESERVE_ALL_ATTR=1 -DFEX_HAS_PRESERVE_ALL_ATTR=1 \
    '-DFEXCORE_PRESERVE_ALL_ATTR=__attribute__((preserve_all))' \
    '-DFEX_PRESERVE_ALL_ATTR=__attribute__((preserve_all))' \
    "$here/harness.cpp" -o "$out/harness" \
    "$B/FEXCore/Source/libFEXCore.a" "$B/FEXCore/Source/libFEXCore_Base.a" \
    "$B/FEXCore/Source/libJemallocDummy.a" "$B/External/fmt/libfmt.a" \
    "$B/External/xxhash/cmake_unofficial/libxxhash.a" "$B/External/SoftFloat-3e/libsoftfloat_3e.a" \
    "$B/External/cephes/libcephes_128bit.a" -lc++
lld="$(rustc --print sysroot)/lib/rustlib/$(rustc -vV | sed -n 's/^host: //p')/bin/rust-lld"
clang -target x86_64-unknown-linux-gnu -O2 -ffreestanding -fno-stack-protector -fPIE -mno-red-zone \
    -c "$here/hello.c" -o "$out/hello.o"
"$lld" -flavor gnu -static --image-base=0x100000000000 -e _start "$out/hello.o" -o "$out/hello"
echo "built $out/harness and $out/hello"
