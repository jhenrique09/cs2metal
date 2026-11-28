//! Links FEXCore and cs2metal's frontend into an arm64 macOS build, when FEXCore
//! has been built (tools/fex-build.sh). Without it the crate builds without the
//! `cs2metal_fex` cfg and `available()` answers false, so the check suite runs on
//! any Mac.

use std::path::PathBuf;
use std::process::Command;

fn main() {
    println!("cargo:rerun-if-env-changed=CS2METAL_FEX_DIR");
    let target = std::env::var("TARGET").unwrap_or_default();
    if target != "aarch64-apple-darwin" {
        return;
    }
    let dir = std::env::var_os("CS2METAL_FEX_DIR")
        .map(PathBuf::from)
        .or_else(|| {
            std::env::var_os("HOME").map(|h| PathBuf::from(h).join("cs2-metal/src/fex-native"))
        });
    let Some(dir) = dir else { return };
    let (src, build) = (dir.join("FEX"), dir.join("build"));
    let core = build.join("FEXCore/Source/libFEXCore.a");
    if !core.exists() {
        println!(
            "cargo:warning=FEXCore is not built in {}; run tools/fex-build.sh",
            dir.display()
        );
        return;
    }
    let manifest = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").unwrap_or_default());
    let frontend = manifest.join("../../native/fex/frontend.cpp");
    println!("cargo:rerun-if-changed={}", frontend.display());
    println!("cargo:rerun-if-changed={}", core.display());
    let out = PathBuf::from(std::env::var("OUT_DIR").unwrap_or_default());
    let object = out.join("frontend.o");
    let include = |p: &str| format!("-I{}", src.join(p).display());
    let status = Command::new("clang++")
        .args([
            "-arch",
            "arm64",
            "-std=c++20",
            "-O2",
            "-g",
            "-fPIC",
            "-Wall",
            "-Wno-unused-parameter",
        ])
        .arg(include("FEXCore/include"))
        .arg(format!("-I{}", build.join("include").display()))
        .arg(include("External/fmt/include"))
        .arg(include("External/unordered_dense/include"))
        .args([
            "-DARCHITECTURE_arm64=1",
            "-DJIT_ARM64",
            "-DFEX_DISABLE_TELEMETRY=1",
            "-DFEXCORE_HAS_PRESERVE_ALL_ATTR=1",
            "-DFEX_HAS_PRESERVE_ALL_ATTR=1",
            "-DFEXCORE_PRESERVE_ALL_ATTR=__attribute__((preserve_all))",
            "-DFEX_PRESERVE_ALL_ATTR=__attribute__((preserve_all))",
            "-c",
        ])
        .arg(&frontend)
        .arg("-o")
        .arg(&object)
        .status();
    if !status.is_ok_and(|s| s.success()) {
        panic!("compiling {} failed", frontend.display());
    }
    let archive = out.join("libcs2metal_fex_frontend.a");
    let _ = std::fs::remove_file(&archive);
    let status = Command::new("ar")
        .arg("crs")
        .arg(&archive)
        .arg(&object)
        .status();
    if !status.is_ok_and(|s| s.success()) {
        panic!("archiving the frontend failed");
    }
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=cs2metal_fex_frontend");
    for (lib, sub) in [
        ("FEXCore", "FEXCore/Source"),
        ("FEXCore_Base", "FEXCore/Source"),
        ("JemallocDummy", "FEXCore/Source"),
        ("fmt", "External/fmt"),
        ("xxhash", "External/xxhash/cmake_unofficial"),
        ("softfloat_3e", "External/SoftFloat-3e"),
        ("cephes_128bit", "External/cephes"),
    ] {
        println!(
            "cargo:rustc-link-search=native={}",
            build.join(sub).display()
        );
        println!("cargo:rustc-link-lib=static={lib}");
    }
    println!("cargo:rustc-link-lib=c++");
    println!("cargo:rustc-cfg=cs2metal_fex");
}
