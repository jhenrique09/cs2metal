#!/usr/bin/env bash
# Builds the probe and runs the series of README.md. Run it with the GPU
# otherwise idle: other work on the GPU shows up as gaps.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
bin="$(mktemp -d)/probe"
trap 'rm -rf "$(dirname "$bin")"' EXIT
clang -arch arm64 -O2 -fobjc-arc -framework Metal -framework Foundation -o "$bin" "$here/probe.m"

series() { echo "== $1"; shift; env "$@"; }
series "a target each"                          "$bin" 200
series "one target"                             TARGETS=1 "$bin" 200
series "two targets in turn"                    TARGETS=2 "$bin" 200
series "a target each, one depth texture"       DEPTH=1 "$bin" 200
series "a target each, sampling the one before" CHAIN=1 "$bin" 200
for n in 79 81; do
    series "one target, $n passes, no timestamps"  TARGETS=1 SAMPLED=0 "$bin" $n
    series "two targets, $n passes, no timestamps" TARGETS=2 SAMPLED=0 "$bin" $n
done
for n in 8 20 40 60 70 78; do
    series "one target, committed every $n passes" TARGETS=1 COMMIT=$n "$bin" 200
done
for n in 20 32 40; do
    series "one target, every $n passes, held and committed together" TARGETS=1 COMMIT=$n HOLD=1 "$bin" 200
done
