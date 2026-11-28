//! The ELF writer: an x86-64 Linux shared object equivalent to what
//! `tools/guest-shims.sh` builds from `guest/shims/*.c` with clang and rust-lld.
//!
//! The layout, with file offsets equal to virtual addresses:
//!
//! ```text
//! R    ELF header, program headers, .hash, .dynsym, .dynstr,
//!      [.gnu.version, .gnu.version_d, .gnu.version_r], .rela.dyn
//! RX   .text: one `jmp qword ptr [rip+slot]` per name, the constructor, and for
//!      SDL the callback thread; int3 between them, so that a linear sweep of
//!      the segment meets only code
//! RW   .data: the names array, the GOT, the table; .init_array; .dynamic
//!      .shstrtab and the section headers, not loaded
//! ```
//!
//! The names array points into `.dynstr`, which holds the same strings. Every
//! address the loader must fix up is an `R_X86_64_RELATIVE` relocation, but the
//! SDL shim's two imports from libpthread, which are `R_X86_64_GLOB_DAT` into
//! its GOT: there is no PLT. The instructions are the ones clang emits for the C
//! shims, byte for byte where the operands allow.

use std::collections::HashMap;

use crate::{Error, Kind};

const PAGE: u64 = 0x1000;
const EHDR: u64 = 64;
const PHDR: u64 = 56;
const SHDR: u64 = 64;
const SYM: u64 = 24;
const RELA: u64 = 24;
const DYN: u64 = 16;

const PT_LOAD: u32 = 1;
const PT_DYNAMIC: u32 = 2;
const PT_GNU_STACK: u32 = 0x6474_e551;
const PF_X: u32 = 1;
const PF_W: u32 = 2;
const PF_R: u32 = 4;

const DT_NULL: u64 = 0;
const DT_NEEDED: u64 = 1;
const DT_HASH: u64 = 4;
const DT_STRTAB: u64 = 5;
const DT_SYMTAB: u64 = 6;
const DT_RELA: u64 = 7;
const DT_RELASZ: u64 = 8;
const DT_RELAENT: u64 = 9;
const DT_STRSZ: u64 = 10;
const DT_SYMENT: u64 = 11;
const DT_SONAME: u64 = 14;
const DT_INIT_ARRAY: u64 = 25;
const DT_INIT_ARRAYSZ: u64 = 27;
const DT_FLAGS: u64 = 30;
const DT_RELACOUNT: u64 = 0x6fff_fff9;
const DT_VERSYM: u64 = 0x6fff_fff0;
const DT_FLAGS_1: u64 = 0x6fff_fffb;
const DT_VERDEF: u64 = 0x6fff_fffc;
const DT_VERDEFNUM: u64 = 0x6fff_fffd;
const DT_VERNEED: u64 = 0x6fff_fffe;
const DT_VERNEEDNUM: u64 = 0x6fff_ffff;
const DF_BIND_NOW: u64 = 0x8;
const DF_1_NOW: u64 = 0x1;

const SHT_PROGBITS: u32 = 1;
const SHT_STRTAB: u32 = 3;
const SHT_RELA: u32 = 4;
const SHT_HASH: u32 = 5;
const SHT_DYNAMIC: u32 = 6;
const SHT_DYNSYM: u32 = 11;
const SHT_INIT_ARRAY: u32 = 14;
const SHT_GNU_VERDEF: u32 = 0x6fff_fffd;
const SHT_GNU_VERNEED: u32 = 0x6fff_fffe;
const SHT_GNU_VERSYM: u32 = 0x6fff_ffff;
const SHF_WRITE: u64 = 1;
const SHF_ALLOC: u64 = 2;
const SHF_EXECINSTR: u64 = 4;

const R_X86_64_GLOB_DAT: u64 = 6;
const R_X86_64_RELATIVE: u64 = 8;
const STB_GLOBAL_STT_FUNC: u8 = 0x12;
const VER_FLG_BASE: u16 = 1;

/// The SDL shim's export version, which the game's modules import.
const SDL_VERSION: &str = "SDL3_0.0.0";
const PTHREAD: &str = "libpthread.so.0";
const GLIBC_VERSION: &str = "GLIBC_2.2.5";
const PTHREAD_IMPORTS: [&str; 2] = ["pthread_create", "pthread_detach"];
/// cs2metal's private system call that hands the SDL callback thread its next call.
const SDL_NEXT_CALLBACK: u32 = 0x4353_0004;
/// Version indices: 1 is the object's own (base), 2 the SDL version, 3 glibc's.
const VERSION_SDL: u16 = 2;
const VERSION_GLIBC: u16 = 3;

/// The System V ELF hash, as `DT_HASH` and the version tables use it.
pub(crate) fn elf_hash(name: &[u8]) -> u32 {
    let mut h: u32 = 0;
    for &c in name {
        h = (h << 4).wrapping_add(u32::from(c));
        let g = h & 0xf000_0000;
        if g != 0 {
            h ^= g >> 24;
        }
        h &= !g;
    }
    h
}

fn align(value: u64, to: u64) -> u64 {
    value.div_ceil(to) * to
}

/// A string table that keeps each string once.
#[derive(Default)]
struct Strings {
    bytes: Vec<u8>,
    at: HashMap<String, u32>,
}

impl Strings {
    fn new() -> Self {
        Self {
            bytes: vec![0],
            at: HashMap::new(),
        }
    }

    fn add(&mut self, s: &str) -> u32 {
        if let Some(&at) = self.at.get(s) {
            return at;
        }
        let at = self.bytes.len() as u32;
        self.bytes.extend_from_slice(s.as_bytes());
        self.bytes.push(0);
        self.at.insert(s.to_owned(), at);
        at
    }
}

/// Where the code refers to.
#[derive(Clone, Copy, Default)]
struct Targets {
    table: u64,
    names: u64,
    got: u64,
}

/// The `.text` contents and where its functions start.
struct Text {
    bytes: Vec<u8>,
    bind: u64,
}

fn rel32(target: u64, next: u64) -> [u8; 4] {
    // Within one small object every distance fits; `as` keeps the two's
    // complement the CPU adds.
    (target.wrapping_sub(next) as u32).to_le_bytes()
}

/// An instruction stream at a known address.
struct Code {
    base: u64,
    bytes: Vec<u8>,
}

impl Code {
    fn here(&self) -> u64 {
        self.base + self.bytes.len() as u64
    }

    fn put(&mut self, b: &[u8]) {
        self.bytes.extend_from_slice(b);
    }

    /// An instruction of `head`, then a rip-relative displacement to `target`,
    /// then `tail`.
    fn rip(&mut self, head: &[u8], target: u64, tail: &[u8]) {
        let next = self.here() + head.len() as u64 + 4 + tail.len() as u64;
        self.put(head);
        self.put(&rel32(target, next));
        self.put(tail);
    }

    fn pad_to(&mut self, to: u64) {
        while self.bytes.len() as u64 % to != 0 {
            self.bytes.push(0xcc);
        }
    }

    /// `rdi` = the table, `rsi` = the names, `edx` = the count, `eax` = the host
    /// call; then the host call through the slot at `fs:0x20`, below the red zone.
    fn host_bind(&mut self, t: Targets, count: u32, call: u32) {
        self.rip(&[0x48, 0x8d, 0x3d], t.table, &[]); // lea rdi,[rip+table]
        self.rip(&[0x48, 0x8d, 0x35], t.names, &[]); // lea rsi,[rip+names]
        self.put(&[0xba]); // mov edx,count
        self.put(&count.to_le_bytes());
        self.put(&[0xb8]); // mov eax,call
        self.put(&call.to_le_bytes());
        self.host_call();
    }

    /// `lea rsp,[rsp-0x80]; call qword ptr fs:[0x20]; lea rsp,[rsp+0x80]`.
    fn host_call(&mut self) {
        self.put(&[0x48, 0x8d, 0x64, 0x24, 0x80]);
        self.put(&[0x64, 0xff, 0x14, 0x25, 0x20, 0x00, 0x00, 0x00]);
        self.put(&[0x48, 0x8d, 0xa4, 0x24, 0x80, 0x00, 0x00, 0x00]);
    }
}

/// The stubs, the constructor, and for SDL the callback thread.
fn text(kind: Kind, base: u64, count: u32, t: Targets) -> Text {
    let mut c = Code {
        base,
        bytes: Vec::new(),
    };
    for i in 0..u64::from(count) {
        c.rip(&[0xff, 0x25], t.table + 8 * i, &[]); // jmp qword ptr [rip+slot]
    }
    c.pad_to(16);
    let bind = c.here();
    if kind != Kind::Sdl {
        c.host_bind(t, count, kind.bind_call());
        c.put(&[0xc3]); // ret
        c.pad_to(16);
        return Text {
            bytes: c.bytes,
            bind,
        };
    }
    // bind(): the pushed word aligns the stack for the calls and is the
    // pthread_t that pthread_create fills.
    // push, the host call (45 bytes), then pthread_create and pthread_detach.
    let bind_len = 1 + 45 + 7 + 3 + 2 + 2 + 6 + 2 + 2 + 2 + 4 + 6 + 2;
    let callbacks = align(bind + bind_len, 16);
    c.put(&[0x50]); // push rax
    c.host_bind(t, count, Kind::Sdl.bind_call());
    c.rip(&[0x48, 0x8d, 0x15], callbacks, &[]); // lea rdx,[rip+callbacks]
    c.put(&[0x48, 0x89, 0xe7]); // mov rdi,rsp
    c.put(&[0x31, 0xf6]); // xor esi,esi
    c.put(&[0x31, 0xc9]); // xor ecx,ecx
    c.rip(&[0xff, 0x15], t.got, &[]); // call [rip+pthread_create]
    c.put(&[0x85, 0xc0]); // test eax,eax
    c.put(&[0x74, 0x02]); // je +2
    c.put(&[0x58, 0xc3]); // pop rax; ret
    c.put(&[0x48, 0x8b, 0x3c, 0x24]); // mov rdi,[rsp]
    c.rip(&[0xff, 0x15], t.got + 8, &[]); // call [rip+pthread_detach]
    c.put(&[0x58, 0xc3]); // pop rax; ret
    debug_assert_eq!(c.here(), bind + bind_len);
    c.pad_to(16);
    debug_assert_eq!(c.here(), callbacks);
    // callbacks(): a call block of five words on the stack; ask the host for the
    // next call until it hands one, make it, and ask again.
    c.put(&[0x53]); // push rbx
    c.put(&[0x48, 0x83, 0xec, 0x30]); // sub rsp,0x30
    c.put(&[0x48, 0x89, 0xe3]); // mov rbx,rsp
    let ask = c.bytes.len();
    c.put(&[0xb8]); // mov eax,SDL_NEXT_CALLBACK
    c.put(&SDL_NEXT_CALLBACK.to_le_bytes());
    c.put(&[0x48, 0x89, 0xdf]); // mov rdi,rbx
    c.host_call();
    c.put(&[0x48, 0x85, 0xc0]); // test rax,rax
    let back = (ask as i64 - (c.bytes.len() as i64 + 2)) as i8;
    c.put(&[0x75, back as u8]); // jne ask
    c.put(&[0x48, 0x8b, 0x7c, 0x24, 0x08]); // mov rdi,[rsp+8]
    c.put(&[0x48, 0x8b, 0x74, 0x24, 0x10]); // mov rsi,[rsp+0x10]
    c.put(&[0x48, 0x8b, 0x54, 0x24, 0x18]); // mov rdx,[rsp+0x18]
    c.put(&[0x48, 0x8b, 0x4c, 0x24, 0x20]); // mov rcx,[rsp+0x20]
    c.put(&[0xff, 0x14, 0x24]); // call [rsp]
    let back = (ask as i64 - (c.bytes.len() as i64 + 2)) as i8;
    c.put(&[0xeb, back as u8]); // jmp ask
    c.pad_to(16);
    Text {
        bytes: c.bytes,
        bind,
    }
}

/// A section header, before its name is placed.
struct Section {
    name: &'static str,
    kind: u32,
    flags: u64,
    addr: u64,
    size: u64,
    link: u32,
    info: u32,
    align: u64,
    entsize: u64,
}

/// Writes the shim of `kind` exporting `names`, in that table order.
pub(crate) fn write(kind: Kind, names: &[String]) -> Result<Vec<u8>, Error> {
    let mut seen = std::collections::HashSet::new();
    for name in names {
        if name.is_empty() || name.contains('\0') {
            return Err(Error::BadName(name.clone()));
        }
        if !seen.insert(name.as_str()) {
            return Err(Error::DuplicateName(name.clone()));
        }
    }
    let count = u32::try_from(names.len())
        .ok()
        .filter(|&n| n < 1 << 24)
        .ok_or(Error::TooManyNames(names.len()))?;
    let versioned = kind == Kind::Sdl;
    let imports: &[&str] = if versioned { &PTHREAD_IMPORTS } else { &[] };

    let mut dynstr = Strings::new();
    let soname = dynstr.add(kind.soname());
    let name_at: Vec<u32> = names.iter().map(|n| dynstr.add(n)).collect();
    let import_at: Vec<u32> = imports.iter().map(|n| dynstr.add(n)).collect();
    let (sdl_version, pthread, glibc) = if versioned {
        (
            dynstr.add(SDL_VERSION),
            dynstr.add(PTHREAD),
            dynstr.add(GLIBC_VERSION),
        )
    } else {
        (0, 0, 0)
    };

    // Symbols: the null one, the imports, then the exports in table order.
    let nsym = 1 + imports.len() as u64 + u64::from(count);
    let symbol_names: Vec<&str> = std::iter::once("")
        .chain(imports.iter().copied())
        .chain(names.iter().map(String::as_str))
        .collect();

    // The read-only segment.
    let phnum = 5u64;
    let hash_at = align(EHDR + PHDR * phnum, 8);
    let nbucket = (nsym / 2).max(1);
    let hash_size = 4 * (2 + nbucket + nsym);
    let dynsym_at = align(hash_at + hash_size, 8);
    let dynstr_at = dynsym_at + SYM * nsym;
    let dynstr_size = dynstr.bytes.len() as u64;
    let mut cursor = dynstr_at + dynstr_size;
    let (versym_at, verdef_at, verneed_at) = if versioned {
        let versym = align(cursor, 2);
        let verdef = align(versym + 2 * nsym, 4);
        let verneed = verdef + 2 * 28;
        cursor = verneed + 32;
        (versym, verdef, verneed)
    } else {
        (0, 0, 0)
    };
    let rela_at = align(cursor, 8);
    let relative = u64::from(count) + 1;
    let rela_size = RELA * (relative + imports.len() as u64);
    let read_end = rela_at + rela_size;

    // The code, whose size does not depend on where the data lands.
    let text_at = align(read_end, PAGE);
    let text_size = text(kind, text_at, count, Targets::default()).bytes.len() as u64;
    let data_at = align(text_at + text_size, PAGE);
    let targets = Targets {
        names: data_at,
        got: data_at + 8 * u64::from(count),
        table: data_at + 8 * u64::from(count) + 8 * imports.len() as u64,
    };
    let code = text(kind, text_at, count, targets);
    let data_size = targets.table + 8 * u64::from(count) - data_at;
    let init_at = align(data_at + data_size, 8);
    let dynamic_at = init_at + 8;

    let mut dynamic: Vec<(u64, u64)> = Vec::new();
    if versioned {
        dynamic.push((DT_NEEDED, u64::from(pthread)));
    }
    dynamic.extend([
        (DT_SONAME, u64::from(soname)),
        (DT_HASH, hash_at),
        (DT_SYMTAB, dynsym_at),
        (DT_SYMENT, SYM),
        (DT_STRTAB, dynstr_at),
        (DT_STRSZ, dynstr_size),
        (DT_RELA, rela_at),
        (DT_RELASZ, rela_size),
        (DT_RELAENT, RELA),
        (DT_RELACOUNT, relative),
        (DT_INIT_ARRAY, init_at),
        (DT_INIT_ARRAYSZ, 8),
    ]);
    if versioned {
        dynamic.extend([
            (DT_VERSYM, versym_at),
            (DT_VERDEF, verdef_at),
            (DT_VERDEFNUM, 2),
            (DT_VERNEED, verneed_at),
            (DT_VERNEEDNUM, 1),
        ]);
    }
    dynamic.extend([
        (DT_FLAGS, DF_BIND_NOW),
        (DT_FLAGS_1, DF_1_NOW),
        (DT_NULL, 0),
    ]);
    let dynamic_size = DYN * dynamic.len() as u64;
    let data_end = dynamic_at + dynamic_size;

    // Sections, then their names and headers after the loaded segments.
    let mut sections = vec![
        Section {
            name: "",
            kind: 0,
            flags: 0,
            addr: 0,
            size: 0,
            link: 0,
            info: 0,
            align: 0,
            entsize: 0,
        },
        Section {
            name: ".hash",
            kind: SHT_HASH,
            flags: SHF_ALLOC,
            addr: hash_at,
            size: hash_size,
            link: 2,
            info: 0,
            align: 8,
            entsize: 4,
        },
        Section {
            name: ".dynsym",
            kind: SHT_DYNSYM,
            flags: SHF_ALLOC,
            addr: dynsym_at,
            size: SYM * nsym,
            link: 3,
            info: 1,
            align: 8,
            entsize: SYM,
        },
        Section {
            name: ".dynstr",
            kind: SHT_STRTAB,
            flags: SHF_ALLOC,
            addr: dynstr_at,
            size: dynstr_size,
            link: 0,
            info: 0,
            align: 1,
            entsize: 0,
        },
    ];
    if versioned {
        sections.extend([
            Section {
                name: ".gnu.version",
                kind: SHT_GNU_VERSYM,
                flags: SHF_ALLOC,
                addr: versym_at,
                size: 2 * nsym,
                link: 2,
                info: 0,
                align: 2,
                entsize: 2,
            },
            Section {
                name: ".gnu.version_d",
                kind: SHT_GNU_VERDEF,
                flags: SHF_ALLOC,
                addr: verdef_at,
                size: 56,
                link: 3,
                info: 2,
                align: 4,
                entsize: 0,
            },
            Section {
                name: ".gnu.version_r",
                kind: SHT_GNU_VERNEED,
                flags: SHF_ALLOC,
                addr: verneed_at,
                size: 32,
                link: 3,
                info: 1,
                align: 4,
                entsize: 0,
            },
        ]);
    }
    let text_index = sections.len() as u16 + 1;
    sections.extend([
        Section {
            name: ".rela.dyn",
            kind: SHT_RELA,
            flags: SHF_ALLOC,
            addr: rela_at,
            size: rela_size,
            link: 2,
            info: 0,
            align: 8,
            entsize: RELA,
        },
        Section {
            name: ".text",
            kind: SHT_PROGBITS,
            flags: SHF_ALLOC | SHF_EXECINSTR,
            addr: text_at,
            size: code.bytes.len() as u64,
            link: 0,
            info: 0,
            align: 16,
            entsize: 0,
        },
        Section {
            name: ".data",
            kind: SHT_PROGBITS,
            flags: SHF_ALLOC | SHF_WRITE,
            addr: data_at,
            size: data_size,
            link: 0,
            info: 0,
            align: 8,
            entsize: 0,
        },
        Section {
            name: ".init_array",
            kind: SHT_INIT_ARRAY,
            flags: SHF_ALLOC | SHF_WRITE,
            addr: init_at,
            size: 8,
            link: 0,
            info: 0,
            align: 8,
            entsize: 8,
        },
        Section {
            name: ".dynamic",
            kind: SHT_DYNAMIC,
            flags: SHF_ALLOC | SHF_WRITE,
            addr: dynamic_at,
            size: dynamic_size,
            link: 3,
            info: 0,
            align: 8,
            entsize: DYN,
        },
    ]);
    let mut shstr = Strings::new();
    let section_names: Vec<u32> = sections.iter().map(|s| shstr.add(s.name)).collect();
    let shstrtab_name = shstr.add(".shstrtab");
    let shstrtab_at = data_end;
    let shoff = align(shstrtab_at + shstr.bytes.len() as u64, 8);
    let shnum = sections.len() as u64 + 1;
    let total = shoff + SHDR * shnum;

    let mut out = Out(vec![0u8; total as usize]);

    // ELF header.
    out.bytes(0, &[0x7f, b'E', b'L', b'F', 2, 1, 1, 0]);
    out.u16(16, 3); // ET_DYN
    out.u16(18, 62); // EM_X86_64
    out.u32(20, 1);
    out.u64(32, EHDR);
    out.u64(40, shoff);
    out.u16(52, EHDR as u16);
    out.u16(54, PHDR as u16);
    out.u16(56, phnum as u16);
    out.u16(58, SHDR as u16);
    out.u16(60, shnum as u16);
    out.u16(62, (shnum - 1) as u16);

    // Program headers.
    let segments = [
        (PT_LOAD, PF_R, 0, read_end, PAGE),
        (PT_LOAD, PF_R | PF_X, text_at, code.bytes.len() as u64, PAGE),
        (PT_LOAD, PF_R | PF_W, data_at, data_end - data_at, PAGE),
        (PT_DYNAMIC, PF_R | PF_W, dynamic_at, dynamic_size, 8),
        (PT_GNU_STACK, PF_R | PF_W, 0, 0, 16),
    ];
    for (i, (kind, flags, at, size, alignment)) in segments.into_iter().enumerate() {
        let h = EHDR + PHDR * i as u64;
        out.u32(h, kind);
        out.u32(h + 4, flags);
        out.u64(h + 8, at);
        out.u64(h + 16, at);
        out.u64(h + 24, at);
        out.u64(h + 32, size);
        out.u64(h + 40, size);
        out.u64(h + 48, alignment);
    }

    // .hash
    let mut buckets = vec![0u32; nbucket as usize];
    let mut chains = vec![0u32; nsym as usize];
    for (i, name) in symbol_names.iter().enumerate().skip(1) {
        let b = (elf_hash(name.as_bytes()) as u64 % nbucket) as usize;
        chains[i] = buckets[b];
        buckets[b] = i as u32;
    }
    out.u32(hash_at, nbucket as u32);
    out.u32(hash_at + 4, nsym as u32);
    for (i, b) in buckets.iter().chain(chains.iter()).enumerate() {
        out.u32(hash_at + 8 + 4 * i as u64, *b);
    }

    // .dynsym
    for (i, &at) in import_at.iter().enumerate() {
        let s = dynsym_at + SYM * (1 + i as u64);
        out.u32(s, at);
        out.bytes(s + 4, &[STB_GLOBAL_STT_FUNC, 0]);
    }
    for (i, &at) in name_at.iter().enumerate() {
        let s = dynsym_at + SYM * (1 + imports.len() as u64 + i as u64);
        out.u32(s, at);
        out.bytes(s + 4, &[STB_GLOBAL_STT_FUNC, 0]);
        out.u16(s + 6, text_index);
        out.u64(s + 8, text_at + 6 * i as u64);
        out.u64(s + 16, 6);
    }

    out.bytes(dynstr_at, &dynstr.bytes);

    if versioned {
        for i in 0..nsym {
            let index = match i {
                0 => 0,
                i if i <= imports.len() as u64 => VERSION_GLIBC,
                _ => VERSION_SDL,
            };
            out.u16(versym_at + 2 * i, index);
        }
        // Two definitions: the object's own name (the base), then SDL's version.
        for (i, (flags, index, name, string)) in [
            (VER_FLG_BASE, 1u16, kind.soname(), soname),
            (0, VERSION_SDL, SDL_VERSION, sdl_version),
        ]
        .into_iter()
        .enumerate()
        {
            let d = verdef_at + 28 * i as u64;
            out.u16(d, 1);
            out.u16(d + 2, flags);
            out.u16(d + 4, index);
            out.u16(d + 6, 1);
            out.u32(d + 8, elf_hash(name.as_bytes()));
            out.u32(d + 12, 20);
            out.u32(d + 16, if i == 0 { 28 } else { 0 });
            out.u32(d + 20, string);
            out.u32(d + 24, 0);
        }
        // One requirement: glibc 2.2.5's libpthread.
        out.u16(verneed_at, 1);
        out.u16(verneed_at + 2, 1);
        out.u32(verneed_at + 4, pthread);
        out.u32(verneed_at + 8, 16);
        out.u32(verneed_at + 12, 0);
        out.u32(verneed_at + 16, elf_hash(GLIBC_VERSION.as_bytes()));
        out.u16(verneed_at + 20, 0);
        out.u16(verneed_at + 22, VERSION_GLIBC);
        out.u32(verneed_at + 24, glibc);
        out.u32(verneed_at + 28, 0);
    }

    // .rela.dyn: the names array and the constructor, then the GOT.
    let relocations = name_at
        .iter()
        .enumerate()
        .map(|(i, &at)| {
            (
                targets.names + 8 * i as u64,
                R_X86_64_RELATIVE,
                dynstr_at + u64::from(at),
            )
        })
        .chain(std::iter::once((init_at, R_X86_64_RELATIVE, code.bind)))
        .chain(
            (0..imports.len() as u64)
                .map(|i| (targets.got + 8 * i, ((1 + i) << 32) | R_X86_64_GLOB_DAT, 0)),
        );
    for (i, (offset, info, addend)) in relocations.enumerate() {
        let r = rela_at + RELA * i as u64;
        out.u64(r, offset);
        out.u64(r + 8, info);
        out.u64(r + 16, addend);
    }

    out.bytes(text_at, &code.bytes);
    // The data the relocations fill holds their addends too, as lld writes it.
    for (i, &at) in name_at.iter().enumerate() {
        out.u64(targets.names + 8 * i as u64, dynstr_at + u64::from(at));
    }
    out.u64(init_at, code.bind);
    for (i, (tag, value)) in dynamic.iter().enumerate() {
        out.u64(dynamic_at + DYN * i as u64, *tag);
        out.u64(dynamic_at + DYN * i as u64 + 8, *value);
    }

    // Section names and headers.
    out.bytes(shstrtab_at, &shstr.bytes);
    for (i, (s, &name)) in sections.iter().zip(&section_names).enumerate() {
        let h = shoff + SHDR * i as u64;
        out.u32(h, name);
        out.u32(h + 4, s.kind);
        out.u64(h + 8, s.flags);
        out.u64(h + 16, s.addr);
        out.u64(h + 24, s.addr);
        out.u64(h + 32, s.size);
        out.u32(h + 40, s.link);
        out.u32(h + 44, s.info);
        out.u64(h + 48, s.align);
        out.u64(h + 56, s.entsize);
    }
    let h = shoff + SHDR * (shnum - 1);
    out.u32(h, shstrtab_name);
    out.u32(h + 4, SHT_STRTAB);
    out.u64(h + 24, shstrtab_at);
    out.u64(h + 32, shstr.bytes.len() as u64);
    out.u64(h + 48, 1);
    Ok(out.0)
}

/// Little-endian writes into a buffer sized beforehand.
struct Out(Vec<u8>);

impl Out {
    fn bytes(&mut self, at: u64, b: &[u8]) {
        let at = at as usize;
        self.0[at..at + b.len()].copy_from_slice(b);
    }
    fn u16(&mut self, at: u64, v: u16) {
        self.bytes(at, &v.to_le_bytes());
    }
    fn u32(&mut self, at: u64, v: u32) {
        self.bytes(at, &v.to_le_bytes());
    }
    fn u64(&mut self, at: u64, v: u64) {
        self.bytes(at, &v.to_le_bytes());
    }
}
