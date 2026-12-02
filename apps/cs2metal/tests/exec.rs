//! Runs the Linux fixtures under `cs2metal exec`, with the rebuilt glibc of
//! tools/guest-glibc.sh and the C++ runtime of the Steam Linux Runtime, and
//! compares each with the output it printed natively on Linux
//! (fixtures/expected). An x86-64 build runs guest code under Rosetta 2; an
//! arm64 build runs it through FEXCore when it has it, and skips otherwise.
#![cfg(any(target_arch = "x86_64", target_arch = "aarch64"))]

use std::path::{Path, PathBuf};
use std::process::Command;

fn root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

/// The runtime's C++ libraries: CS2METAL_RUNTIME_LIBS, or where install.sh puts them.
fn runtime_libs() -> Option<PathBuf> {
    let dir = std::env::var_os("CS2METAL_RUNTIME_LIBS")
        .map(PathBuf::from)
        .or_else(|| {
            std::env::var_os("HOME")
                .map(|h| PathBuf::from(h).join("cs2-metal/data/sniper/files/lib/x86_64-linux-gnu"))
        })?;
    dir.join("libstdc++.so.6").exists().then_some(dir)
}

fn run(name: &str, args: &[&str], needs_cxx: bool) {
    let fixtures = root().join("target/fixtures");
    let glibc = root().join("target/guest-glibc");
    if !fixtures.join(name).exists() || !glibc.join("ld-linux-x86-64.so.2").exists() {
        eprintln!("skipped: {name}; run tools/fixtures.sh and tools/guest-glibc.sh");
        return;
    }
    let mut command = Command::new(env!("CARGO_BIN_EXE_cs2metal"));
    command
        .current_dir(&fixtures)
        .arg("exec")
        .arg("--glibc")
        .arg(&glibc);
    if needs_cxx {
        let Some(libs) = runtime_libs() else {
            eprintln!("skipped: {name}; the Steam Linux Runtime's libstdc++ was not found");
            return;
        };
        command.arg("--library-path").arg(libs);
    }
    let out = command
        .args([
            "--env",
            "CS2METAL_FIXTURE=set",
            "--env",
            "PATH=/usr/bin:/bin",
        ])
        .arg(name)
        .args(args)
        .output()
        .expect("run cs2metal exec");
    if String::from_utf8_lossy(&out.stderr).contains("guest code runs only in an x86-64 process") {
        eprintln!("skipped: {name}; this build has no FEXCore");
        return;
    }
    let status = out.status.code().expect("an exit status");
    let actual = format!("{}exit: {status}", String::from_utf8_lossy(&out.stdout));
    let expected =
        std::fs::read_to_string(root().join("fixtures/expected").join(format!("{name}.txt")))
            .expect("expected output");
    assert_eq!(
        actual,
        expected.trim_end(),
        "{name} under cs2metal; stderr:\n{}",
        String::from_utf8_lossy(&out.stderr)
    );
}

#[test]
fn hello() {
    run("hello", &["one", "two words"], false);
}

#[test]
fn stack_guard() {
    run("stack_guard", &[], false);
}

#[test]
fn ifunc() {
    run("ifunc", &[], false);
}

#[test]
fn scope() {
    run("scope", &[], false);
}

#[test]
fn dlopen() {
    run("dlopen", &[], false);
}

#[test]
fn cxx() {
    run("cxx", &[], true);
}

#[test]
fn clock() {
    run("clock", &[], false);
}

/// Two threads passing messages keep x86's store order: in software where the
/// host lacks the cross-architecture entitlement, in the processor where it has
/// it. With `FEX_TSOENABLED=0` and no entitlement the same run reads about a
/// thousand slots out of order in 327 million (2 December 2026, M4 Pro).
#[test]
fn memorder() {
    run("memorder", &[], false);
}

/// The system calls numbered `number` in a traced run of a fixture, or `None`
/// where the fixtures are not built.
fn traced_calls(name: &str, number: u64, variables: &[(&str, &str)]) -> Option<usize> {
    let fixtures = root().join("target/fixtures");
    let glibc = root().join("target/guest-glibc");
    if !fixtures.join(name).exists() || !glibc.join("ld-linux-x86-64.so.2").exists() {
        eprintln!("skipped: {name}; run tools/fixtures.sh and tools/guest-glibc.sh");
        return None;
    }
    let out = Command::new(env!("CARGO_BIN_EXE_cs2metal"))
        .current_dir(&fixtures)
        .env("CS2METAL_TRACE", "1")
        .envs(variables.iter().copied())
        .arg("exec")
        .arg("--glibc")
        .arg(&glibc)
        .arg(name)
        .output()
        .expect("run cs2metal exec");
    assert_eq!(out.status.code(), Some(0), "{name} traced");
    let call = format!("cs2metal: syscall {number}(");
    Some(
        String::from_utf8_lossy(&out.stderr)
            .lines()
            .filter(|line| line.starts_with(&call))
            .count(),
    )
}

/// The guest reads its clocks through the vDSO: of the more than a thousand
/// reads the clock fixture makes, only those the vDSO leaves to the system call
/// reach the host (the thread's processor time, and the unknown clock). Without
/// the vDSO every read is a system call.
#[test]
fn the_clock_is_read_without_system_calls() {
    const CLOCK_GETTIME: u64 = 228;
    let Some(with) = traced_calls("clock", CLOCK_GETTIME, &[]) else {
        return;
    };
    assert_eq!(with, 2, "clock_gettime system calls with the vDSO");
    let without = traced_calls("clock", CLOCK_GETTIME, &[("CS2METAL_NO_VDSO", "1")]).expect("run");
    assert!(
        without > 1000,
        "{without} clock_gettime system calls without the vDSO"
    );
}

#[test]
fn tls_from_four_threads() {
    run("tls", &[], false);
}

#[test]
fn tlsprobe_from_four_threads() {
    run("tlsprobe", &[], false);
}

/// `cs2metal run` on a stand-in installation: the hello fixture as
/// game/bin/linuxsteamrt64/cs2. It must verify the baseline, refuse a modified
/// installation, and start the program from game/ with the engine's arguments.
#[test]
fn run_verifies_the_installation_and_starts_from_game() {
    let fixtures = root().join("target/fixtures");
    let glibc = root().join("target/guest-glibc");
    if !fixtures.join("hello").exists() || !glibc.join("ld-linux-x86-64.so.2").exists() {
        eprintln!("skipped: run; run tools/fixtures.sh and tools/guest-glibc.sh");
        return;
    }
    let dir = tempfile::tempdir().expect("temp dir");
    let bin = dir.path().join("game/bin/linuxsteamrt64");
    std::fs::create_dir_all(&bin).expect("mkdir");
    std::fs::copy(fixtures.join("hello"), bin.join("cs2")).expect("copy");
    // The runtime and the baseline live outside the installation, as they do for
    // the real game.
    let outside = tempfile::tempdir().expect("temp dir");
    let runtime = outside.path().join("runtime");
    std::fs::create_dir_all(runtime.join("lib/x86_64-linux-gnu")).expect("mkdir");
    let baseline = outside.path().join("baseline.json");
    let record = Command::new(env!("CARGO_BIN_EXE_cs2metal"))
        .args(["baseline", "record"])
        .arg(dir.path())
        .arg("--output")
        .arg(&baseline)
        .output()
        .expect("record");
    assert!(record.status.success());

    let run = || {
        Command::new(env!("CARGO_BIN_EXE_cs2metal"))
            .arg("run")
            .arg("--game-dir")
            .arg(dir.path())
            .arg("--runtime-dir")
            .arg(&runtime)
            .arg("--glibc")
            .arg(&glibc)
            .arg("--baseline")
            .arg(&baseline)
            .args(["--", "-dedicated", "+map"])
            .output()
            .expect("run")
    };
    let out = run();
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert_eq!(
        out.status.code(),
        Some(3),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(stdout.contains("argv[1]=-dedicated"));
    assert!(stdout.contains("argv[2]=+map"));

    std::fs::write(bin.join("cs2"), b"changed").expect("modify");
    let refused = run();
    assert_eq!(
        refused.status.code(),
        Some(4),
        "a modified installation is refused"
    );
}
