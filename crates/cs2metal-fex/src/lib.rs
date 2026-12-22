//! The native arm64 host's CPU: FEXCore, linked in (docs/NATIVE_ROUTE_DECISION.md).
//!
//! The frontend (`native/fex/frontend.cpp`) runs each guest thread as a FEXCore
//! thread on its host thread and hands every guest system call to the handler
//! given to [`init`], in the registers' layout the Rosetta host's system call
//! entry uses. This crate is only that interface: the Linux system call layer
//! lives in `cs2metal-linux`.
//!
//! Without FEXCore (any build but arm64 macOS, or FEXCore not built), every
//! function is present and [`available`] is false.

/// The registers of a guest system call: `cs2metal_loader::SyscallFrame`'s layout.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default)]
pub struct Frame {
    pub number: u64,
    pub arg5: u64,
    pub arg4: u64,
    pub arg3: u64,
    pub arg2: u64,
    pub arg1: u64,
    pub arg0: u64,
    pub saved_rbx: u64,
    pub saved_rbp: u64,
    pub return_address: u64,
}

/// Answers a guest system call; the result goes to `rax`.
pub type SyscallHandler = extern "C" fn(&mut Frame) -> u64;

/// Answers a host call from a bridge's entry: the id it left in `r11`, the
/// guest's sixteen general registers in FEXCore's order, and its xmm0 to xmm15.
pub type HostcallHandler = extern "C" fn(u64, *mut u64, *mut u128);

/// Names the executable guest mapping an address is in: writes its start and
/// end to the two words it is given and returns 1 when the guest may write to
/// it and 0 when not, or returns -1 when the address is in none or the answer
/// cannot be had now. FEXCore's decoder reads guest code only inside the range
/// it is told, and its disk cache takes a block only if all of it lies in one.
pub type RangeHandler = extern "C" fn(u64, *mut u64) -> i32;

/// FEXCore's order of the general registers: the x86 encoding's.
pub mod reg {
    pub const RAX: usize = 0;
    pub const RCX: usize = 1;
    pub const RDX: usize = 2;
    pub const RBX: usize = 3;
    pub const RSP: usize = 4;
    pub const RBP: usize = 5;
    pub const RSI: usize = 6;
    pub const RDI: usize = 7;
    pub const R8: usize = 8;
    pub const R9: usize = 9;
    pub const R10: usize = 10;
    pub const R11: usize = 11;
}

/// Whether this build carries FEXCore.
pub const fn available() -> bool {
    cfg!(cs2metal_fex)
}

#[cfg(cs2metal_fex)]
mod imp {
    use super::{HostcallHandler, RangeHandler, SyscallHandler};

    unsafe extern "C" {
        fn cs2fex_init(
            syscall: SyscallHandler,
            host: HostcallHandler,
            range: RangeHandler,
            tsc_numer: u32,
            tsc_denom: u32,
            translations: *const std::ffi::c_char,
        ) -> i32;
        fn cs2fex_host_id(id: *mut std::ffi::c_char);
        fn cs2fex_syscall_stub() -> u64;
        fn cs2fex_hostcall_stub() -> u64;
        fn cs2fex_run(rip: u64, rsp: u64, fs: u64) -> u64;
        fn cs2fex_leave(status: u64);
        fn cs2fex_set_fs(fs: u64);
        fn cs2fex_fs() -> u64;
        fn cs2fex_regs() -> *mut u64;
        fn cs2fex_invalidate(addr: u64, len: u64);
        fn cs2fex_pc_in_code(pc: u64) -> i32;
        fn cs2fex_guest_rip(pc: u64) -> u64;
        fn cs2fex_guest_trampoline(rip: u64) -> u64;
    }

    /// The frequency of the counter `rdtsc` is made from, `CNTFRQ_EL0`.
    fn counter_hz() -> u64 {
        let hz: u64;
        // SAFETY: reads a system register that EL0 may read; touches no
        // memory and no flags.
        unsafe {
            core::arch::asm!("mrs {}, cntfrq_el0", out(reg) hz, options(nomem, nostack, preserves_flags));
        }
        hz
    }

    pub fn init(
        syscall: SyscallHandler,
        host: HostcallHandler,
        range: RangeHandler,
        translations: Option<&std::ffi::CStr>,
    ) -> bool {
        let (numer, denom) = super::tsc_ratio(counter_hz());
        let translations = translations.map_or(std::ptr::null(), std::ffi::CStr::as_ptr);
        // SAFETY: called once, before any guest code runs; the string, when
        // there is one, is copied before the call returns.
        unsafe { cs2fex_init(syscall, host, range, numer, denom, translations) == 0 }
    }
    pub fn host_id() -> Option<String> {
        let mut id = [0 as std::ffi::c_char; 33];
        // SAFETY: the frontend writes at most 32 digits and a NUL.
        unsafe { cs2fex_host_id(id.as_mut_ptr()) };
        // SAFETY: NUL-terminated by the frontend, or by the array's zeros.
        let id = unsafe { std::ffi::CStr::from_ptr(id.as_ptr()) };
        let id = id.to_str().ok()?;
        (id.len() == 32).then(|| id.to_owned())
    }
    pub fn syscall_stub() -> u64 {
        // SAFETY: reads a value set by init.
        unsafe { cs2fex_syscall_stub() }
    }
    pub fn hostcall_stub() -> u64 {
        // SAFETY: as above.
        unsafe { cs2fex_hostcall_stub() }
    }
    pub unsafe fn run(rip: u64, rsp: u64, fs: u64) -> u64 {
        // SAFETY: the caller's contract.
        unsafe { cs2fex_run(rip, rsp, fs) }
    }
    pub fn leave(status: u64) {
        // SAFETY: only marks the calling thread's state.
        unsafe { cs2fex_leave(status) }
    }
    pub fn set_fs(fs: u64) {
        // SAFETY: as above.
        unsafe { cs2fex_set_fs(fs) }
    }
    pub fn fs() -> u64 {
        // SAFETY: as above.
        unsafe { cs2fex_fs() }
    }
    pub fn regs() -> *mut u64 {
        // SAFETY: as above.
        unsafe { cs2fex_regs() }
    }
    pub fn invalidate(addr: u64, len: u64) {
        // SAFETY: FEXCore takes its own locks.
        unsafe { cs2fex_invalidate(addr, len) }
    }
    pub fn pc_in_code(pc: u64) -> bool {
        // SAFETY: reads the calling thread's code buffers.
        unsafe { cs2fex_pc_in_code(pc) != 0 }
    }
    pub fn guest_rip(pc: u64) -> u64 {
        // SAFETY: as above.
        unsafe { cs2fex_guest_rip(pc) }
    }
    pub fn guest_trampoline(rip: u64) -> u64 {
        // SAFETY: only records rip in the frontend's table.
        unsafe { cs2fex_guest_trampoline(rip) }
    }
}

#[cfg(not(cs2metal_fex))]
mod imp {
    use super::{HostcallHandler, RangeHandler, SyscallHandler};

    pub fn init(
        _: SyscallHandler,
        _: HostcallHandler,
        _: RangeHandler,
        _: Option<&std::ffi::CStr>,
    ) -> bool {
        false
    }
    pub fn host_id() -> Option<String> {
        None
    }
    pub fn syscall_stub() -> u64 {
        0
    }
    pub fn hostcall_stub() -> u64 {
        0
    }
    pub unsafe fn run(_: u64, _: u64, _: u64) -> u64 {
        eprintln!("cs2metal: this build has no FEXCore");
        std::process::abort()
    }
    pub fn leave(_: u64) {}
    pub fn set_fs(_: u64) {}
    pub fn fs() -> u64 {
        0
    }
    pub fn regs() -> *mut u64 {
        std::ptr::null_mut()
    }
    pub fn invalidate(_: u64, _: u64) {}
    pub fn pc_in_code(_: u64) -> bool {
        false
    }
    pub fn guest_rip(_: u64) -> u64 {
        0
    }
    pub fn guest_trampoline(_: u64) -> u64 {
        0
    }
}

/// What the guest's `rdtsc` is made of: the host's counter, of `counter_hz`
/// ticks a second, times the first number and divided by the second gives
/// nanoseconds, which is the 1,000 MHz time-stamp counter the guest is told it
/// has (`cs2metal-linux`'s `/proc/cpuinfo`).
///
/// The ratio is in lowest terms because the translated code multiplies in 64
/// bits. Apple's counter runs at 24 MHz: with 1,000,000,000 over 24,000,000 the
/// product passed 64 bits every 768.6 seconds of the Mac's uptime and the
/// guest's counter went back by as much; with 125 over 3 it lasts 194 years. A
/// frequency that does not fit the divisor, or zero, gives the
/// counter as it is.
pub fn tsc_ratio(counter_hz: u64) -> (u32, u32) {
    const NANOS: u64 = 1_000_000_000;
    let Ok(hz) = u32::try_from(counter_hz) else {
        return (1, 1);
    };
    if hz == 0 {
        return (1, 1);
    }
    let (mut a, mut b) = (NANOS, u64::from(hz));
    while b != 0 {
        (a, b) = (b, a % b);
    }
    ((NANOS / a) as u32, hz / a as u32)
}

/// Starts FEXCore with the system call and host call handlers, and the one
/// that names guest mappings. `translations`, when given, is a directory of
/// this build's own, ending in a slash, where FEXCore keeps its translations
/// from one run to the next. False when this build has no FEXCore or it could
/// not start.
pub fn init(
    syscall: SyscallHandler,
    host: HostcallHandler,
    range: RangeHandler,
    translations: Option<&std::ffi::CStr>,
) -> bool {
    imp::init(syscall, host, range, translations)
}

/// What tells this build of the host from another: 32 hexadecimal digits, the
/// UUID its linker gave it. FEXCore is linked in, so builds that translate
/// differently differ in it. `None` without FEXCore.
pub fn host_id() -> Option<String> {
    imp::host_id()
}

/// The guest address of the stub `syscall; ret`, which the guest's system call
/// slot (`fs:0x20`) must hold.
pub fn syscall_stub() -> u64 {
    imp::syscall_stub()
}

/// The guest address of the host call instruction. A bridge entry loads its id
/// into `r11` and jumps there; the instruction returns to the entry's caller.
pub fn hostcall_stub() -> u64 {
    imp::hostcall_stub()
}

/// Runs a guest thread on the calling host thread until it calls [`leave`] from
/// a system call, and returns the status given.
///
/// # Safety
///
/// `rip` must be guest code, `rsp` a guest stack, `fs` the guest thread pointer;
/// the guest may then do anything a Linux process may.
pub unsafe fn run(rip: u64, rsp: u64, fs: u64) -> u64 {
    // SAFETY: the caller's contract.
    unsafe { imp::run(rip, rsp, fs) }
}

/// Ends the calling guest thread when the system call being answered returns.
pub fn leave(status: u64) {
    imp::leave(status)
}

/// Sets the calling guest thread's `fs` base.
pub fn set_fs(fs: u64) {
    imp::set_fs(fs)
}

/// The calling guest thread's `fs` base.
pub fn fs() -> u64 {
    imp::fs()
}

/// The calling guest thread's general registers, in FEXCore's order ([`reg`]),
/// or null outside guest code.
pub fn regs() -> *mut u64 {
    imp::regs()
}

/// Drops every translation of the guest code in `[addr, addr + len)`.
pub fn invalidate(addr: u64, len: u64) {
    imp::invalidate(addr, len)
}

/// Whether `pc` is in the calling thread's translated code.
pub fn pc_in_code(pc: u64) -> bool {
    imp::pc_in_code(pc)
}

/// The guest `rip` that a host `pc` in translated code stands for.
pub fn guest_rip(pc: u64) -> u64 {
    imp::guest_rip(pc)
}

/// A native function pointer that runs the guest function at `rip` when native
/// code calls it on a thread that is in a host call: a callback a guest hands to
/// a native library. Its arguments are moved from AAPCS64 to the x86-64 System
/// V convention as host calls move them the other way. 0 when none is left.
pub fn guest_trampoline(rip: u64) -> u64 {
    imp::guest_trampoline(rip)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_counter_ratio_is_in_lowest_terms() {
        assert_eq!(tsc_ratio(24_000_000), (125, 3));
        assert_eq!(tsc_ratio(1_000_000_000), (1, 1));
        assert_eq!(tsc_ratio(19_200_000), (625, 12));
        assert_eq!(tsc_ratio(3_000_000_000), (1, 3));
    }

    #[test]
    fn a_frequency_that_cannot_be_used_leaves_the_counter_as_it_is() {
        assert_eq!(tsc_ratio(0), (1, 1));
        assert_eq!(tsc_ratio(u64::from(u32::MAX) + 1), (1, 1));
    }

    #[test]
    fn the_ratio_gives_nanoseconds_long_after_the_old_one_wrapped() {
        // 24 MHz for a year: the product with 1,000,000,000 passed 64 bits
        // after 768.6 seconds.
        let (numer, denom) = tsc_ratio(24_000_000);
        let ticks: u64 = 24_000_000 * 365 * 24 * 3600;
        assert!(ticks.checked_mul(1_000_000_000).is_none());
        let nanos = ticks.checked_mul(u64::from(numer)).expect("no overflow") / u64::from(denom);
        assert_eq!(nanos, 365 * 24 * 3600 * 1_000_000_000);
        let years = u64::MAX / u64::from(numer) / 24_000_000 / (365 * 24 * 3600);
        assert_eq!(years, 194);
    }
}
