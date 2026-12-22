//! The native arm64 host's side of the process start and the guest's threads,
//! with FEXCore as the CPU (docs/NATIVE_ROUTE_DECISION.md).
//!
//! What the Rosetta host does with the GS bridge, this does with the
//! translator: the guest's thread pointer is FEXCore's `fs` base, the system
//! call slot at `fs:0x20` holds FEXCore's `syscall; ret` stub, and a thread
//! ends by leaving FEXCore's run. ld.so is mapped through [`crate::gmem`], as
//! everything else the guest maps, since its segments are 4 KiB-aligned.
//!
//! In any build without FEXCore this module is present and [`available`] is
//! false.

use std::os::fd::AsRawFd;
use std::path::Path;

use cs2metal_elf::consts::PT_LOAD;

use crate::gmem::{self, GUEST_PAGE};

/// Whether guest code can run in this process through FEXCore.
pub(crate) fn available() -> bool {
    cs2metal_fex::available()
}

/// Drops FEXCore's translations of guest code in `[addr, addr + len)`.
pub(crate) fn invalidate(addr: u64, len: u64) {
    if available() {
        cs2metal_fex::invalidate(addr, len);
    }
}

/// The offset of `tcbhead_t.sysinfo`, the system call slot, in a glibc 2.31
/// thread control block on x86-64.
const SYSINFO: u64 = 0x20;

/// Points the system call slot of the control block at `tp` at FEXCore's stub,
/// as the Rosetta host's `attach` points it at the bridge.
///
/// # Safety
///
/// `tp` must be a guest thread control block, at least a `tcbhead_t` long.
pub(crate) unsafe fn attach(tp: u64) {
    if tp != 0 {
        // SAFETY: the caller's contract.
        unsafe {
            std::ptr::write_unaligned((tp + SYSINFO) as *mut u64, cs2metal_fex::syscall_stub())
        };
    }
}

/// `arch_prctl(ARCH_SET_FS, addr)`: the new thread pointer is FEXCore's `fs`
/// base, and its control block gets the system call slot.
pub(crate) fn set_thread_pointer(tp: u64) {
    // SAFETY: glibc passes its thread control block, a tcbhead_t at least.
    unsafe { attach(tp) };
    cs2metal_fex::set_fs(tp);
}

/// The calling guest thread's pointer.
pub(crate) fn thread_pointer() -> u64 {
    cs2metal_fex::fs()
}

/// Runs a guest thread on this host thread until it exits; returns its status.
///
/// # Safety
///
/// `rip`, `rsp`, and `tls` are where the kernel would start the thread.
pub(crate) unsafe fn run_thread(rip: u64, rsp: u64, tls: u64) -> u64 {
    // SAFETY: tls is glibc's control block for the thread.
    unsafe { attach(tls) };
    // SAFETY: the caller's contract.
    unsafe { cs2metal_fex::run(rip, rsp, tls) }
}

/// Ends the calling guest thread when its system call returns.
pub(crate) fn leave(status: u64) {
    cs2metal_fex::leave(status);
}

extern "C" fn on_syscall(frame: &mut cs2metal_fex::Frame) -> u64 {
    // SAFETY: cs2metal_fex::Frame and SyscallFrame are both repr(C) with the
    // same ten u64 fields in the same order.
    let frame = unsafe { &mut *std::ptr::from_mut(frame).cast::<cs2metal_loader::SyscallFrame>() };
    crate::syscall::handle(frame)
}

extern "C" fn on_hostcall(id: u64, regs: *mut u64, xmm: *mut u128) {
    crate::hostcall::call(id, regs, xmm);
}

extern "C" fn on_range(addr: u64, range: *mut u64) -> i32 {
    let Some((start, end, writable)) = gmem::code_range(addr) else {
        return -1;
    };
    // SAFETY: the frontend passes two words of its own to write.
    unsafe {
        range.write(start);
        range.add(1).write(end);
    }
    i32::from(writable)
}

/// Starts FEXCore once.
pub(crate) fn init() -> bool {
    static STARTED: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *STARTED.get_or_init(|| {
        let translations = crate::translations::prepare();
        cs2metal_fex::init(on_syscall, on_hostcall, on_range, translations.as_deref())
    })
}

/// Where an ELF object was put: its load bias, entry, and program headers.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Mapped {
    pub entry: u64,
    pub phdr: u64,
    pub phnum: u64,
}

/// Maps an ELF object as the kernel maps a program: its span reserved, then
/// each `PT_LOAD` segment in place, with its bss zeroed.
pub(crate) fn map_elf(path: &Path) -> std::io::Result<Mapped> {
    let bad = |what: &str| {
        std::io::Error::new(
            std::io::ErrorKind::InvalidData,
            format!("{}: {what}", path.display()),
        )
    };
    let data = std::fs::read(path)?;
    let elf = cs2metal_elf::parse(&data).map_err(|e| bad(&e.to_string()))?;
    let file = std::fs::File::open(path)?;
    let fd = i64::from(file.as_raw_fd());
    let loads: Vec<_> = elf.segments.iter().filter(|s| s.kind == PT_LOAD).collect();
    let low = loads
        .iter()
        .map(|s| s.vaddr & !(GUEST_PAGE - 1))
        .min()
        .ok_or_else(|| bad("no PT_LOAD"))?;
    let high = loads
        .iter()
        .map(|s| (s.vaddr + s.memory_size).div_ceil(GUEST_PAGE) * GUEST_PAGE)
        .max()
        .unwrap_or(low);
    const PRIVATE: u64 = 0x02;
    const FIXED: u64 = 0x10;
    const ANONYMOUS: u64 = 0x20;
    let base = gmem::mmap(0, high - low, 0, PRIVATE | ANONYMOUS, -1, 0);
    if base < 0 {
        return Err(bad("no room for the image"));
    }
    let bias = base as u64 - low;
    if std::env::var_os("CS2METAL_MAPS").is_some() {
        eprintln!(
            "cs2metal: map {:#x}-{:#x} offset 0x0 {}",
            base,
            base as u64 + (high - low),
            path.display()
        );
    }
    for s in &loads {
        let prot = u64::from(s.flags & 4 != 0)
            | u64::from(s.flags & 2 != 0) << 1
            | u64::from(s.flags & 1 != 0) << 2;
        let start = (s.vaddr & !(GUEST_PAGE - 1)) + bias;
        let file_end = s.vaddr + s.file_size + bias;
        let mem_end = (s.vaddr + s.memory_size).div_ceil(GUEST_PAGE) * GUEST_PAGE + bias;
        let mapped_end = file_end.div_ceil(GUEST_PAGE) * GUEST_PAGE;
        if s.file_size > 0 {
            let at = gmem::mmap(
                start,
                mapped_end - start,
                prot | 2,
                PRIVATE | FIXED,
                fd,
                s.offset & !(GUEST_PAGE - 1),
            );
            if at < 0 {
                return Err(bad("a segment could not be mapped"));
            }
            // The rest of the last file page is the start of the bss.
            // SAFETY: inside the segment just mapped writable.
            unsafe {
                std::ptr::write_bytes(file_end as *mut u8, 0, (mapped_end - file_end) as usize)
            };
        }
        if mem_end > mapped_end {
            let at = gmem::mmap(
                mapped_end,
                mem_end - mapped_end,
                prot,
                PRIVATE | FIXED | ANONYMOUS,
                -1,
                0,
            );
            if at < 0 {
                return Err(bad("the bss could not be mapped"));
            }
        }
        gmem::mprotect(start, mapped_end.max(start) - start, prot);
    }
    let phdr = elf
        .segments
        .iter()
        .find(|s| s.kind == cs2metal_elf::consts::PT_PHDR)
        .map(|s| s.vaddr)
        .or_else(|| {
            let phoff = data
                .get(32..40)
                .map_or(0, |b| u64::from_le_bytes(b.try_into().unwrap_or([0; 8])));
            loads
                .iter()
                .find(|s| phoff >= s.offset && phoff < s.offset + s.file_size)
                .map(|s| phoff - s.offset + s.vaddr)
        })
        .ok_or_else(|| bad("no program headers in memory"))?;
    Ok(Mapped {
        entry: elf.entry + bias,
        phdr: phdr + bias,
        phnum: elf.segments.len() as u64,
    })
}
