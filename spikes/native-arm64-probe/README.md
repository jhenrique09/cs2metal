# Probe: kernel support for a translator, on this Mac

Reports what macOS gives a native arm64 process that would translate x86-64
code: cross-architecture support, hardware TSO for a thread, the custom x18 ABI,
a child spawned with 4 KiB pages, and `MAP_JIT` code. Results and their reasons
are in the [native route study](../../docs/NATIVE_ROUTE_STUDY_2026-11-28.md).

    clang -arch arm64 -O1 -o /tmp/native-probe spikes/native-arm64-probe/probe.c
    /tmp/native-probe
