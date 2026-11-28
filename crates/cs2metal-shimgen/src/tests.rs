use std::path::{Path, PathBuf};
use std::process::Command;

use cs2metal_elf::{Elf, SymbolBinding, SymbolKind, consts::PT_GNU_STACK};
use iced_x86::{Decoder, DecoderOptions, Instruction, Mnemonic, OpKind, Register};

use super::*;

fn names(list: &[&str]) -> Vec<String> {
    list.iter().map(|s| (*s).to_owned()).collect()
}

const R_X86_64_GLOB_DAT: u32 = 6;
const R_X86_64_RELATIVE: u32 = 8;

/// The file bytes at a virtual address, through the object's `PT_LOAD`s.
fn at<'a>(elf: &Elf, data: &'a [u8], vaddr: u64) -> &'a [u8] {
    let s = elf
        .segments
        .iter()
        .find(|s| s.kind == 1 && (s.vaddr..s.vaddr + s.file_size).contains(&vaddr))
        .expect("a loaded address");
    &data[(vaddr - s.vaddr + s.offset) as usize..(s.offset + s.file_size) as usize]
}

/// What a relocation at `offset` adds: where a pointer the loader fills points.
fn addend_at(elf: &Elf, offset: u64) -> u64 {
    elf.relocations
        .entries
        .iter()
        .find(|r| r.offset == offset && r.kind == R_X86_64_RELATIVE)
        .map(|r| r.addend as u64)
        .expect("a relative relocation")
}

/// The constructor's instructions, up to and including its first `ret`, and,
/// for SDL, those that follow it to the second.
fn constructor(elf: &Elf, data: &[u8], returns: usize) -> Vec<Instruction> {
    let start = addend_at(elf, elf.initializers.init_array.expect("an init array"));
    let mut decoder = Decoder::with_ip(64, at(elf, data, start), start, DecoderOptions::NONE);
    let mut out = Vec::new();
    let mut seen = 0;
    while decoder.can_decode() {
        let i = decoder.decode();
        out.push(i);
        if i.mnemonic() == Mnemonic::Ret {
            seen += 1;
            if seen == returns {
                break;
            }
        }
    }
    out
}

/// An instruction's shape, without addresses: what two builds of the same code
/// share.
fn shape(i: &Instruction) -> (Mnemonic, Vec<OpKind>, Vec<Register>, Register, i64) {
    let kinds: Vec<OpKind> = (0..i.op_count()).map(|n| i.op_kind(n)).collect();
    let registers: Vec<Register> = (0..i.op_count()).map(|n| i.op_register(n)).collect();
    let immediate = kinds
        .iter()
        .position(|k| {
            matches!(
                k,
                OpKind::Immediate32 | OpKind::Immediate8to64 | OpKind::Immediate8
            )
        })
        .map_or(0, |n| i.immediate(n as u32) as i64);
    (
        i.mnemonic(),
        kinds,
        registers,
        i.segment_prefix(),
        immediate,
    )
}

/// The table's address: the target of the first stub's jump.
fn table(elf: &Elf, data: &[u8]) -> u64 {
    let first = elf.exports().next().expect("an export").value;
    let mut decoder = Decoder::with_ip(64, at(elf, data, first), first, DecoderOptions::NONE);
    decoder.decode().ip_rel_memory_address()
}

#[test]
fn the_version_hashes_are_the_linkers() {
    // As lld wrote them for the clang-built SDL shim.
    assert_eq!(write::elf_hash(b"libSDL3.so.0"), 0x088a_f790);
    assert_eq!(write::elf_hash(b"SDL3_0.0.0"), 0x0928_6be0);
    assert_eq!(write::elf_hash(b"GLIBC_2.2.5"), 0x0969_1a75);
}

#[test]
fn each_shim_exports_its_names_as_jumps_through_its_table() {
    let list = names(&[
        "Steam_A",
        "Steam_B",
        "SteamAPI_C",
        "Breakpad_SteamSendMiniDump",
    ]);
    for kind in Kind::ALL {
        let data = write(kind, &list).expect("writes");
        let elf = cs2metal_elf::parse(&data).expect("parses");
        assert_eq!(elf.soname.as_deref(), Some(kind.soname()));
        assert!(elf.flags.bind_now);
        assert!(!elf.flags.text_relocations);
        assert_eq!(elf.initializers.init_array_entries, 1);
        let stack = elf
            .segments
            .iter()
            .find(|s| s.kind == PT_GNU_STACK)
            .expect("a stack header");
        assert!(!stack.executable(), "{kind:?}: an executable stack");
        assert!(
            elf.segments
                .iter()
                .all(|s| !(s.writable() && s.executable()))
        );

        let exports: Vec<_> = elf.exports().collect();
        assert_eq!(
            exports.iter().map(|s| s.name.as_str()).collect::<Vec<_>>(),
            list
        );
        let table = table(&elf, &data);
        for (n, symbol) in exports.iter().enumerate() {
            assert_eq!(symbol.kind, SymbolKind::Func);
            assert_eq!(symbol.binding, SymbolBinding::Global);
            assert_eq!(symbol.size, 6);
            let mut decoder = Decoder::with_ip(
                64,
                at(&elf, &data, symbol.value),
                symbol.value,
                DecoderOptions::NONE,
            );
            let jump = decoder.decode();
            assert_eq!(jump.len(), 6);
            assert_eq!(jump.mnemonic(), Mnemonic::Jmp);
            assert!(jump.is_ip_rel_memory_operand());
            assert_eq!(
                jump.ip_rel_memory_address(),
                table + 8 * n as u64,
                "{}",
                symbol.name
            );
        }

        // The names array: one pointer per name, in table order, to its string.
        let instructions = constructor(&elf, &data, 1);
        let names_at = instructions
            .iter()
            .find(|i| i.mnemonic() == Mnemonic::Lea && i.op0_register() == Register::RSI)
            .expect("lea rsi")
            .ip_rel_memory_address();
        for (n, name) in list.iter().enumerate() {
            let pointer = addend_at(&elf, names_at + 8 * n as u64);
            let string = at(&elf, &data, pointer);
            assert_eq!(&string[..name.len() + 1], format!("{name}\0").as_bytes());
        }

        // bind(): the table, the names, the count, the call, through fs:0x20.
        let rdi = instructions
            .iter()
            .find(|i| i.mnemonic() == Mnemonic::Lea && i.op0_register() == Register::RDI)
            .expect("lea rdi");
        assert_eq!(rdi.ip_rel_memory_address(), table);
        let moved = |r: Register| {
            instructions
                .iter()
                .find(|i| i.mnemonic() == Mnemonic::Mov && i.op0_register() == r)
                .map(|i| i.immediate(1))
        };
        assert_eq!(moved(Register::EDX), Some(list.len() as u64));
        assert_eq!(moved(Register::EAX), Some(u64::from(kind.bind_call())));
        let call = instructions
            .iter()
            .find(|i| i.mnemonic() == Mnemonic::Call)
            .expect("a call");
        assert_eq!(call.segment_prefix(), Register::FS);
        assert_eq!(call.memory_displacement64(), 0x20);

        let sections = cs2metal_elf::section_names(&data)
            .expect("reads")
            .expect("has sections");
        for wanted in [
            ".dynsym",
            ".dynstr",
            ".hash",
            ".rela.dyn",
            ".text",
            ".data",
            ".init_array",
            ".dynamic",
            ".shstrtab",
        ] {
            assert!(
                sections.iter().any(|s| s == wanted),
                "{kind:?}: no {wanted}"
            );
        }
        assert_eq!(
            sections.iter().any(|s| s.starts_with(".gnu.version")),
            kind == Kind::Sdl
        );
    }
}

#[test]
fn the_sdl_shim_carries_sdls_version_and_imports_its_thread_from_glibc() {
    let list = names(&["SDL_Init", "SDL_Quit"]);
    let data = write(Kind::Sdl, &list).expect("writes");
    let elf = cs2metal_elf::parse(&data).expect("parses");
    assert_eq!(elf.needed, ["libpthread.so.0"]);
    assert_eq!(elf.version_definitions, ["SDL3_0.0.0"]);
    assert_eq!(elf.version_needs.len(), 1);
    assert_eq!(elf.version_needs[0].library, "libpthread.so.0");
    assert_eq!(elf.version_needs[0].versions, ["GLIBC_2.2.5"]);
    for export in elf.exports() {
        let version = export.version.as_ref().expect("a version");
        assert_eq!(version.name, "SDL3_0.0.0");
        assert!(!version.hidden);
    }
    let imports: Vec<_> = elf.imports().collect();
    assert_eq!(
        imports.iter().map(|s| s.name.as_str()).collect::<Vec<_>>(),
        ["pthread_create", "pthread_detach"]
    );
    for import in &imports {
        let version = import.version.as_ref().expect("a version");
        assert_eq!(version.name, "GLIBC_2.2.5");
        assert_eq!(version.library.as_deref(), Some("libpthread.so.0"));
    }
    // Two GOT entries the loader binds, and no PLT.
    let bound: Vec<_> = elf
        .relocations
        .entries
        .iter()
        .filter(|r| r.kind == R_X86_64_GLOB_DAT)
        .collect();
    assert_eq!(bound.len(), 2);
    assert_eq!(elf.relocations.counts.len(), 2);

    // bind() then starts the callback thread: pthread_create(&t, 0, callbacks, 0),
    // and pthread_detach(t) when that succeeds.
    let instructions = constructor(&elf, &data, 2);
    let calls: Vec<_> = instructions
        .iter()
        .filter(|i| i.mnemonic() == Mnemonic::Call)
        .collect();
    assert_eq!(calls.len(), 3);
    assert_eq!(calls[1].ip_rel_memory_address(), bound[0].offset);
    assert_eq!(calls[2].ip_rel_memory_address(), bound[1].offset);
    let callbacks = instructions
        .iter()
        .find(|i| i.mnemonic() == Mnemonic::Lea && i.op0_register() == Register::RDX)
        .expect("lea rdx")
        .ip_rel_memory_address();

    // The thread asks the host for its next call (0x43530004) into a block on its
    // stack, and makes it with four arguments.
    let mut decoder = Decoder::with_ip(
        64,
        at(&elf, &data, callbacks),
        callbacks,
        DecoderOptions::NONE,
    );
    let body: Vec<Instruction> = (0..16).map(|_| decoder.decode()).collect();
    assert!(body.iter().all(|i| i.mnemonic() != Mnemonic::INVALID));
    assert!(body.iter().any(|i| i.mnemonic() == Mnemonic::Mov
        && i.op0_register() == Register::EAX
        && i.immediate(1) == 0x4353_0004));
    let host = body
        .iter()
        .find(|i| i.mnemonic() == Mnemonic::Call && i.segment_prefix() == Register::FS)
        .expect("the host call");
    assert_eq!(host.memory_displacement64(), 0x20);
    assert!(body.iter().any(|i| i.mnemonic() == Mnemonic::Call
        && i.memory_base() == Register::RSP
        && i.memory_displacement64() == 0));
    let jump = body.last().expect("a last instruction");
    assert_eq!(jump.mnemonic(), Mnemonic::Jmp);
    assert!(jump.near_branch64() > callbacks && jump.near_branch64() < jump.ip());
}

#[test]
fn the_text_segment_holds_only_code() {
    let data = write(Kind::Sdl, &names(&["SDL_A", "SDL_B", "SDL_C"])).expect("writes");
    let elf = cs2metal_elf::parse(&data).expect("parses");
    let text = elf
        .segments
        .iter()
        .find(|s| s.kind == 1 && s.executable())
        .expect("a text segment");
    let bytes = &data[text.offset as usize..(text.offset + text.file_size) as usize];
    let mut decoder = Decoder::with_ip(64, bytes, text.vaddr, DecoderOptions::NONE);
    while decoder.can_decode() {
        let i = decoder.decode();
        assert_ne!(i.mnemonic(), Mnemonic::INVALID, "at {:#x}", i.ip());
    }
}

#[test]
fn bad_name_lists_are_refused() {
    assert_eq!(
        write(Kind::Steam, &names(&["A", "A"])),
        Err(Error::DuplicateName("A".to_owned()))
    );
    assert_eq!(
        write(Kind::Steam, &names(&[""])),
        Err(Error::BadName(String::new()))
    );
    assert!(write(Kind::Vulkan, &[]).is_ok());
}

#[test]
fn the_sdl_list_is_sdls_functions_in_text_sorted() {
    // A generated shim is an object with SDL_ exports in .text and undefined
    // imports, as the game's SDL has.
    let library =
        write(Kind::Vulkan, &names(&["SDL_b", "vkFoo", "SDL_a", "SDL_c"])).expect("writes");
    assert_eq!(
        sdl_names(&library).expect("reads"),
        ["SDL_a", "SDL_b", "SDL_c"]
    );
    let library = write(Kind::Sdl, &names(&["SDL_z", "SDL_y"])).expect("writes");
    assert_eq!(sdl_names(&library).expect("reads"), ["SDL_y", "SDL_z"]);
}

#[test]
fn the_sdl_list_never_panics_on_malformed_input() {
    let library = write(Kind::Sdl, &names(&["SDL_a"])).expect("writes");
    for len in (0..library.len()).step_by(7) {
        let _ = sdl_names(&library[..len]);
    }
    for at in (0..library.len()).step_by(3) {
        let mut bad = library.clone();
        bad[at] ^= 0xff;
        let _ = sdl_names(&bad);
    }
}

#[test]
fn the_steam_list_is_the_clients_functions_sorted_then_the_hosts_three() {
    use macho::testing::*;
    let client = fat(&[(
        X86_64,
        thin(
            X86_64,
            &[
                ("_Steam_Zeta", EXTERNAL, 1),
                ("_SteamAPI_Alpha", EXTERNAL, 1),
                ("_CreateInterface", EXTERNAL, 1),
                ("_g_data", EXTERNAL, 2),
            ],
        ),
    )]);
    let list = steam_names(&client).expect("reads");
    assert_eq!(
        list,
        [
            "CreateInterface",
            "SteamAPI_Alpha",
            "Steam_Zeta",
            "Steam_IsKnownInterface",
            "Steam_NotifyMissingInterface",
            "Breakpad_SteamSendMiniDump",
        ]
    );
    assert!(write(Kind::Steam, &list).is_ok());
}

// --- The C shims, built with clang where it is installed ---

/// Where `tools/guest-shims.sh` finds rust-lld.
fn rust_lld() -> Option<PathBuf> {
    let sysroot = Command::new("rustc")
        .args(["--print", "sysroot"])
        .output()
        .ok()?;
    let host = Command::new("rustc").arg("-vV").output().ok()?;
    let sysroot = String::from_utf8(sysroot.stdout).ok()?;
    let host = String::from_utf8(host.stdout).ok()?;
    let host = host.lines().find_map(|l| l.strip_prefix("host: "))?;
    let lld = Path::new(sysroot.trim()).join(format!("lib/rustlib/{host}/bin/rust-lld"));
    lld.exists().then_some(lld)
}

/// The C shim of `kind` for `list`, built as `tools/guest-shims.sh` builds it;
/// `None` without clang or rust-lld, or for SDL without a guest libpthread
/// (`CS2METAL_GUEST_GLIBC`, else the checkout's `target/guest-glibc`).
fn clang_shim(kind: Kind, list: &[String], dir: &Path) -> Option<Vec<u8>> {
    let lld = rust_lld()?;
    Command::new("clang").arg("--version").output().ok()?;
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let (source, header, macro_name) = match kind {
        Kind::Steam => (
            "steamclient.c",
            Some("steamclient_names.h"),
            "STEAM_SHIM_NAMES",
        ),
        Kind::Sdl => ("libSDL3.so.0.c", Some("libSDL3_names.h"), "SDL_SHIM_NAMES"),
        Kind::Vulkan => ("libvulkan.so.1.c", None, ""),
    };
    if let Some(header) = header {
        let mut text = format!("#define {macro_name}(X) \\\n");
        for (n, name) in list.iter().enumerate() {
            text.push_str(&format!("    X({name}, {n}) \\\n"));
        }
        text.push('\n');
        std::fs::write(dir.join(header), text).ok()?;
    }
    let src = root.join("guest/shims").join(source);
    let object = dir.join("shim.o");
    let compiled = Command::new("clang")
        .args([
            "-target",
            "x86_64-unknown-linux-gnu",
            "-O2",
            "-fPIC",
            "-ffreestanding",
        ])
        .args([
            "-fno-stack-protector",
            "-g0",
            "-fno-ident",
            "-Wall",
            "-Werror",
            "-c",
        ])
        .arg(format!("-I{}", dir.display()))
        .arg(&src)
        .arg("-o")
        .arg(&object)
        .status()
        .ok()?;
    assert!(compiled.success(), "clang failed on {source}");
    let out = dir.join(kind.soname());
    let mut link = Command::new(lld);
    link.args(["-flavor", "gnu", "-shared", "--hash-style=gnu", "-z", "now"])
        .args(["-soname", kind.soname()]);
    if kind == Kind::Sdl {
        let glibc = std::env::var_os("CS2METAL_GUEST_GLIBC")
            .map(PathBuf::from)
            .unwrap_or_else(|| root.join("target/guest-glibc"));
        let pthread = glibc.join("libpthread.so.0");
        if !pthread.exists() {
            return None;
        }
        link.arg(format!(
            "--version-script={}",
            root.join("guest/shims/libSDL3.so.0.map").display()
        ));
        link.arg(&object).arg(pthread);
    } else {
        link.arg(&object);
    }
    let linked = link.arg("-o").arg(&out).status().ok()?;
    assert!(linked.success(), "rust-lld failed on {source}");
    std::fs::read(out).ok()
}

#[test]
fn the_shims_match_the_ones_clang_builds_from_the_c_sources() {
    let dir = tempfile::tempdir().expect("a temporary directory");
    for kind in Kind::ALL {
        let list = match kind {
            Kind::Steam => names(&["SteamAPI_A", "Steam_B", "Steam_IsKnownInterface"]),
            Kind::Sdl => names(&["SDL_A", "SDL_B", "SDL_C"]),
            Kind::Vulkan => VULKAN_NAMES.iter().map(|s| (*s).to_owned()).collect(),
        };
        let Some(theirs) = clang_shim(kind, &list, dir.path()) else {
            eprintln!("{kind:?}: no clang, rust-lld, or guest libpthread here: not compared");
            continue;
        };
        let ours = write(kind, &list).expect("writes");
        let (a, b) = (
            cs2metal_elf::parse(&ours).expect("ours parses"),
            cs2metal_elf::parse(&theirs).expect("theirs parses"),
        );
        assert_eq!(a.soname, b.soname);
        assert_eq!(a.needed, b.needed);
        assert_eq!(a.version_definitions, b.version_definitions);
        assert_eq!(a.version_needs, b.version_needs);
        let symbols = |e: &Elf| {
            let mut s: Vec<_> = e
                .symbols
                .iter()
                .filter(|s| !s.name.is_empty())
                .map(|s| {
                    (
                        s.name.clone(),
                        s.kind,
                        s.binding,
                        s.defined,
                        s.size,
                        s.version.clone(),
                    )
                })
                .collect();
            s.sort();
            s
        };
        assert_eq!(symbols(&a), symbols(&b), "{kind:?}");
        // The stubs in table order.
        let order = |e: &Elf| {
            let mut s: Vec<_> = e.exports().map(|s| (s.value, s.name.clone())).collect();
            s.sort();
            s.into_iter().map(|(_, n)| n).collect::<Vec<_>>()
        };
        assert_eq!(order(&a), order(&b), "{kind:?}");
        // The constructor, instruction by instruction, but for the calls into
        // pthread, which clang makes through a PLT and the writer through the GOT.
        let returns = if kind == Kind::Sdl { 2 } else { 1 };
        let strip = |list: Vec<Instruction>| {
            list.iter()
                .map(|i| {
                    if i.mnemonic() == Mnemonic::Call
                        && i.segment_prefix() != Register::FS
                        && i.memory_base() != Register::RSP
                    {
                        (Mnemonic::Call, vec![], vec![], Register::None, 0)
                    } else {
                        shape(i)
                    }
                })
                .collect::<Vec<_>>()
        };
        assert_eq!(
            strip(constructor(&a, &ours, returns)),
            strip(constructor(&b, &theirs, returns)),
            "{kind:?}"
        );
    }
}
