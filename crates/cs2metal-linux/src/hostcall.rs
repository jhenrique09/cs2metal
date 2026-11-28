//! Host calls of the native arm64 host: guest code calling a native function.
//!
//! A bridge's entry, in guest memory, is x86 code of 22 bytes: it loads its id
//! into `r11` and jumps to FEXCore's host call instruction, which calls
//! [`call`] with the guest's registers in memory and then returns to the
//! entry's caller. [`call`] moves the arguments from the x86-64 System V
//! convention to AAPCS64 and calls the native function:
//!
//! - integer and pointer arguments: `rdi`, `rsi`, `rdx`, `rcx`, `r8`, `r9` to
//!   `x0` to `x5`, and the first two words on the guest's stack to `x6` and `x7`,
//!   where a seventh and an eighth argument are; eight more words go to the host
//!   stack, where a ninth and later are when each takes eight bytes;
//! - floating-point arguments: `xmm0` to `xmm7` to `v0` to `v7`, which both
//!   conventions fill in order independently of the integer registers;
//! - results: `x0` to `rax`, `x1` to `rdx`, `v0` and `v1` to `xmm0` and `xmm1`.
//!
//! That covers every function whose arguments are scalars or pointers, with no
//! more than eight of each class, or more when each extra one takes eight bytes,
//! and none variadic. A function outside that needs an entry of its own kind.

use std::sync::Mutex;

/// A native function a guest entry reaches.
#[derive(Debug, Clone, Copy)]
struct Target {
    address: u64,
}

static TARGETS: Mutex<Vec<Target>> = Mutex::new(Vec::new());

/// The guest memory the entries are written to, and how much of it is used.
static ENTRIES: Mutex<(u64, u64)> = Mutex::new((0, 0));
const ENTRY_SIZE: u64 = 32;
const ENTRIES_SIZE: u64 = 1 << 22;

/// Makes a guest entry that calls `address`, a native function, and returns
/// its guest address; 0 when guest memory for it could not be had.
pub(crate) fn entry(address: u64) -> u64 {
    let Ok(mut targets) = TARGETS.lock() else {
        return 0;
    };
    let Ok(mut entries) = ENTRIES.lock() else {
        return 0;
    };
    if entries.0 == 0 {
        // RW|EXEC for the guest, MAP_PRIVATE|MAP_ANONYMOUS.
        let at = crate::gmem::mmap(0, ENTRIES_SIZE, 7, 0x22, -1, 0);
        if at < 0 {
            return 0;
        }
        *entries = (at as u64, 0);
    }
    if entries.1 + ENTRY_SIZE > ENTRIES_SIZE {
        return 0;
    }
    let id = targets.len() as u64;
    targets.push(Target { address });
    let at = entries.0 + entries.1;
    entries.1 += ENTRY_SIZE;
    let mut code = [0x90u8; ENTRY_SIZE as usize];
    // mov r11, imm64
    code[0] = 0x49;
    code[1] = 0xbb;
    code[2..10].copy_from_slice(&id.to_le_bytes());
    // jmp qword ptr [rip + 0], then the target
    code[10..16].copy_from_slice(&[0xff, 0x25, 0, 0, 0, 0]);
    code[16..24].copy_from_slice(&cs2metal_fex::hostcall_stub().to_le_bytes());
    // SAFETY: the entry lies in the guest memory mapped above, writable.
    unsafe { std::ptr::copy_nonoverlapping(code.as_ptr(), at as *mut u8, code.len()) };
    at
}

/// Answers a host call: the entry `id`, the guest's sixteen general registers
/// in FEXCore's order, and its sixteen xmm registers.
pub(crate) fn call(id: u64, regs: *mut u64, xmm: *mut u128) {
    use cs2metal_fex::reg;
    let target = TARGETS
        .lock()
        .ok()
        .and_then(|t| t.get(id as usize).copied());
    let Some(target) = target else {
        eprintln!("cs2metal: a guest entry called host call {id}, which does not exist");
        std::process::abort();
    };
    // SAFETY: FEXCore passes the calling thread's guest state, 16 registers of
    // each kind, live for the call.
    let (gpr, vec) = unsafe {
        (
            std::slice::from_raw_parts_mut(regs, 16),
            std::slice::from_raw_parts_mut(xmm, 16),
        )
    };
    let sp = gpr[reg::RSP];
    let mut ints = [0u64; 16];
    ints[..6].copy_from_slice(&[
        gpr[reg::RDI],
        gpr[reg::RSI],
        gpr[reg::RDX],
        gpr[reg::RCX],
        gpr[reg::R8],
        gpr[reg::R9],
    ]);
    for (i, slot) in ints[6..].iter_mut().enumerate() {
        // SAFETY: the words above the return address on the guest's stack; a
        // function with fewer arguments ignores what they hold. The stack is
        // mapped well past them.
        *slot = unsafe { std::ptr::read_unaligned((sp + 8 + 8 * i as u64) as *const u64) };
    }
    let mut floats = [0u128; 8];
    floats.copy_from_slice(&vec[..8]);
    // SAFETY: target.address is the native function this entry was made for.
    let (r0, r1, v0, v1) = unsafe { native_call(target.address, &ints, &floats) };
    gpr[reg::RAX] = r0;
    gpr[reg::RDX] = r1;
    vec[0] = v0;
    vec[1] = v1;
}

/// Calls a native function with the arguments in `ints` (`x0` to `x7`, then
/// eight words of stack) and `floats` (`v0` to `v7`); returns `x0`, `x1`, `v0`,
/// and `v1`.
///
/// # Safety
///
/// `target` must be a native function that takes no more than this passes.
#[cfg(target_arch = "aarch64")]
unsafe fn native_call(target: u64, ints: &[u64; 16], floats: &[u128; 8]) -> (u64, u64, u128, u128) {
    let mut results = [0u64; 6];
    // SAFETY: the caller's contract. The operands live in callee-saved
    // registers, which the call preserves; eight words of stack arguments are
    // copied below the stack pointer, 16-byte aligned, where AAPCS64 places
    // them, and the stack pointer is restored after.
    unsafe {
        core::arch::asm!(
            "sub sp, sp, #64",
            "ldp x9, x10, [x20, #64]",
            "stp x9, x10, [sp, #0]",
            "ldp x9, x10, [x20, #80]",
            "stp x9, x10, [sp, #16]",
            "ldp x9, x10, [x20, #96]",
            "stp x9, x10, [sp, #32]",
            "ldp x9, x10, [x20, #112]",
            "stp x9, x10, [sp, #48]",
            "ldp q0, q1, [x21, #0]",
            "ldp q2, q3, [x21, #32]",
            "ldp q4, q5, [x21, #64]",
            "ldp q6, q7, [x21, #96]",
            "ldp x0, x1, [x20, #0]",
            "ldp x2, x3, [x20, #16]",
            "ldp x4, x5, [x20, #32]",
            "ldp x6, x7, [x20, #48]",
            "blr x23",
            "add sp, sp, #64",
            "stp x0, x1, [x22, #0]",
            "stp q0, q1, [x22, #16]",
            in("x20") ints.as_ptr(),
            in("x21") floats.as_ptr(),
            in("x22") results.as_mut_ptr(),
            in("x23") target,
            clobber_abi("C"),
        );
    }
    let v = |lo: u64, hi: u64| u128::from(lo) | u128::from(hi) << 64;
    (
        results[0],
        results[1],
        v(results[2], results[3]),
        v(results[4], results[5]),
    )
}

#[cfg(not(target_arch = "aarch64"))]
unsafe fn native_call(_: u64, _: &[u64; 16], _: &[u128; 8]) -> (u64, u64, u128, u128) {
    (0, 0, 0, 0)
}
