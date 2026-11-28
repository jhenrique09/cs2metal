# Spike: x86-64 Linux code in a native arm64 process

Runs a static x86-64 Linux program with FEXCore as the translator, in a native
arm64 macOS process, with a few Linux system calls answered by the harness. It is
the first evidence for the [native route](../../docs/NATIVE_ROUTE_DECISION.md);
what it measured is in the [study](../../docs/NATIVE_ROUTE_STUDY_2026-11-28.md).

    tools/fex-build.sh                  # FEXCore for macOS, once
    spikes/native-fex/build.sh          # the harness and hello, in target/spikes/native-fex
    target/spikes/native-fex/harness target/spikes/native-fex/hello a b

The program prints, computes, and exits with status 42 when its arithmetic was
right.
