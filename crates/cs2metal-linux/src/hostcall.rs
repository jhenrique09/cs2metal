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
//!
//! An entry made with `callbacks` also looks at the six register arguments
//! for guest functions: a pointer into guest code, handed to a native library
//! that would call it as native code. Each is passed as a FEXCore trampoline
//! that runs the guest function instead (the Steam client library takes such
//! hooks from the game's `libsteam_api.so` and calls them later, from inside
//! another call).

use std::sync::atomic::{AtomicU8, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Mutex, OnceLock};

/// What a guest entry calls.
#[derive(Debug, Clone, Copy)]
pub(crate) enum Target {
    /// A native function.
    Function(u64),
    /// Method `n` of the native C++ object a guest proxy holds in its second
    /// word: the proxy arrives as the first argument (`this`) and the real
    /// object takes its place.
    ProxySlot(u64),
}

#[derive(Debug, Clone, Copy)]
struct Entry {
    target: Target,
    /// Whether the return fixup applies to what it returns.
    fixed: bool,
    /// Whether guest functions among its arguments become trampolines.
    callbacks: bool,
}

/// The entries, by id. Every host call looks its entry up here, from every
/// guest thread at once and thousands of times a frame, so the lookup takes no
/// lock: an entry is written once, before its id is published in the table's
/// length, and never changes after. Making an entry is rare and takes
/// [`MAKING`].
struct Entries {
    /// `Target`'s address or method number.
    value: Box<[AtomicU64]>,
    /// `FLAG_PROXY`, `FLAG_FIXED`, and `FLAG_CALLBACKS`.
    flags: Box<[AtomicU8]>,
    /// How many entries are published.
    len: AtomicUsize,
}

const FLAG_PROXY: u8 = 1;
const FLAG_FIXED: u8 = 2;
const FLAG_CALLBACKS: u8 = 4;

impl Entries {
    fn new(capacity: usize) -> Self {
        Self {
            value: (0..capacity).map(|_| AtomicU64::new(0)).collect(),
            flags: (0..capacity).map(|_| AtomicU8::new(0)).collect(),
            len: AtomicUsize::new(0),
        }
    }

    /// The entry `id`, if it was made.
    fn get(&self, id: u64) -> Option<Entry> {
        let id = usize::try_from(id).ok()?;
        if id >= self.len.load(Ordering::Acquire) {
            return None;
        }
        let (value, flags) = (
            self.value[id].load(Ordering::Relaxed),
            self.flags[id].load(Ordering::Relaxed),
        );
        Some(Entry {
            target: if flags & FLAG_PROXY != 0 {
                Target::ProxySlot(value)
            } else {
                Target::Function(value)
            },
            fixed: flags & FLAG_FIXED != 0,
            callbacks: flags & FLAG_CALLBACKS != 0,
        })
    }

    /// The id the next entry takes; `None` when the table is full. Only the
    /// holder of [`MAKING`] calls this and [`Entries::publish`].
    fn next(&self) -> Option<usize> {
        let id = self.len.load(Ordering::Acquire);
        (id < self.value.len()).then_some(id)
    }

    /// Writes entry `id`, the one [`Entries::next`] gave, and publishes it.
    fn publish(&self, id: usize, entry: Entry) {
        let (value, proxy) = match entry.target {
            Target::Function(address) => (address, 0),
            Target::ProxySlot(n) => (n, FLAG_PROXY),
        };
        let flags = proxy
            | if entry.fixed { FLAG_FIXED } else { 0 }
            | if entry.callbacks { FLAG_CALLBACKS } else { 0 };
        self.value[id].store(value, Ordering::Relaxed);
        self.flags[id].store(flags, Ordering::Relaxed);
        self.len.store(id + 1, Ordering::Release);
    }
}

/// As many entries as fit in their guest memory, at 32 bytes each.
fn entries() -> &'static Entries {
    static TABLE: OnceLock<Entries> = OnceLock::new();
    TABLE.get_or_init(|| Entries::new((ENTRIES_SIZE / 32) as usize))
}

/// Held while an entry is made.
static MAKING: Mutex<()> = Mutex::new(());

/// Rewrites what a fixed entry's function returns before the guest sees it:
/// the Steam bridge turns native interface pointers into guest proxies. A
/// function's address, or 0 while none is installed; read without a lock, as
/// the entries are.
static FIXUP: AtomicUsize = AtomicUsize::new(0);

/// Installs the return fixup of fixed entries.
pub(crate) fn set_return_fixup(fixup: extern "C" fn(u64) -> u64) {
    FIXUP.store(fixup as usize, Ordering::Release);
}

/// The return fixup, if one is installed.
fn return_fixup() -> Option<extern "C" fn(u64) -> u64> {
    let fixup = FIXUP.load(Ordering::Acquire);
    // SAFETY: only set_return_fixup stores here, from a function of this type.
    (fixup != 0).then(|| unsafe { std::mem::transmute::<usize, extern "C" fn(u64) -> u64>(fixup) })
}

/// The guest memory the entries are written to, and how much of it is used.
static ENTRIES: Mutex<(u64, u64)> = Mutex::new((0, 0));
const ENTRIES_SIZE: u64 = 1 << 22;

/// Makes a guest entry that calls `address`, a native function, and returns
/// its guest address; 0 when guest memory for it could not be had.
pub(crate) fn entry(address: u64) -> u64 {
    make(Target::Function(address), false)
}

/// Makes a guest entry for `target`, with the return fixup when `fixed`.
pub(crate) fn make(target: Target, fixed: bool) -> u64 {
    make_with(target, fixed, false)
}

/// As [`make`], and when `callbacks`, guest functions among the arguments are
/// passed as trampolines.
pub(crate) fn make_with(target: Target, fixed: bool, callbacks: bool) -> u64 {
    let Ok(_making) = MAKING.lock() else {
        return 0;
    };
    let table = entries();
    let Some(slot) = table.next() else {
        return 0;
    };
    let id = slot as u64;
    let mut code = Vec::with_capacity(24);
    code.extend([0x49, 0xbb]); // movabs r11, id
    code.extend(id.to_le_bytes());
    code.extend([0xff, 0x25, 0, 0, 0, 0]); // jmp qword ptr [rip], then the address
    code.extend(cs2metal_fex::hostcall_stub().to_le_bytes());
    let at = place(&code);
    if at != 0 {
        table.publish(
            slot,
            Entry {
                target,
                fixed,
                callbacks,
            },
        );
    }
    at
}

/// Guest code that adds one to the 64-bit word at `counter` and goes on to
/// `entry` with every argument as the caller left it: for a trace that counts
/// calls. It changes only `r11` and the flags, which no call preserves.
pub(crate) fn counted(entry: u64, counter: u64) -> u64 {
    let mut code = Vec::with_capacity(32);
    code.extend([0x49, 0xbb]); // movabs r11, counter
    code.extend(counter.to_le_bytes());
    code.extend([0xf0, 0x49, 0xff, 0x03]); // lock inc qword ptr [r11]
    code.extend([0xff, 0x25, 0, 0, 0, 0]); // jmp qword ptr [rip], then entry
    code.extend(entry.to_le_bytes());
    place(&code)
}

/// Copies `code` into the entries' guest memory; its address, or 0.
fn place(code: &[u8]) -> u64 {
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
    let size = (code.len() as u64).div_ceil(32) * 32;
    if entries.1 + size > ENTRIES_SIZE {
        return 0;
    }
    let at = entries.0 + entries.1;
    entries.1 += size;
    // SAFETY: inside the entries' guest memory, writable, and not yet given out.
    unsafe { std::ptr::copy_nonoverlapping(code.as_ptr(), at as *mut u8, code.len()) };
    at
}

/// Answers a host call: the entry `id`, the guest's sixteen general registers
/// in FEXCore's order, and its sixteen xmm registers.
pub(crate) fn call(id: u64, regs: *mut u64, xmm: *mut u128) {
    use cs2metal_fex::reg;
    let Some(entry) = entries().get(id) else {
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
    let address = match entry.target {
        Target::Function(address) => address,
        Target::ProxySlot(n) => {
            // SAFETY: a guest proxy is [vtable, real object] and the real
            // object's first word is its vtable, as the Steam bridge made them.
            unsafe {
                let real = std::ptr::read_unaligned((ints[0] + 8) as *const u64);
                ints[0] = real;
                let vtable = std::ptr::read_unaligned(real as *const u64);
                std::ptr::read_unaligned((vtable + 8 * n) as *const u64)
            }
        }
    };
    if entry.callbacks {
        // `this`, for a method, is a native object, not a guest function.
        let first = usize::from(matches!(entry.target, Target::ProxySlot(_)));
        for arg in &mut ints[first..6] {
            if let Some(trampoline) = callback(*arg) {
                *arg = trampoline;
            }
        }
    }
    let traced = tracing();
    if traced {
        eprintln!(
            "cs2metal: host call {} ({:#x}, {:#x}, {:#x}, {:#x}, {:#x}, {:#x}) from {:#x}",
            name(address),
            ints[0],
            ints[1],
            ints[2],
            ints[3],
            ints[4],
            ints[5],
            // SAFETY: the return address at the top of the guest's stack.
            unsafe { std::ptr::read_unaligned(sp as *const u64) }
        );
    }
    let slow = slow_calls();
    let started = slow.map(|_| std::time::Instant::now());
    // SAFETY: address is the native function this entry was made for.
    let (r0, r1, v0, v1) = unsafe { native_call(address, &ints, &floats) };
    if let (Some(limit), Some(started)) = (slow, started) {
        let took = started.elapsed();
        if took >= limit {
            report_slow(address, took);
        }
    }
    if traced {
        eprintln!("cs2metal:   = {r0:#x}");
    }
    let fixup = if entry.fixed { return_fixup() } else { None };
    gpr[reg::RAX] = fixup.map_or(r0, |f| f(r0));
    gpr[reg::RDX] = r1;
    vec[0] = v0;
    vec[1] = v1;
}

/// `CS2METAL_SLOW_CALLS=<ms>`: name every host call that takes at least that
/// long, with the thread that made it and the time of day, to find what holds
/// a frame. Off by default: it reads the clock twice a call.
fn slow_calls() -> Option<std::time::Duration> {
    static LIMIT: std::sync::OnceLock<Option<std::time::Duration>> = std::sync::OnceLock::new();
    *LIMIT.get_or_init(|| {
        std::env::var("CS2METAL_SLOW_CALLS")
            .ok()
            .and_then(|v| v.parse::<u64>().ok())
            .map(std::time::Duration::from_millis)
    })
}

fn report_slow(address: u64, took: std::time::Duration) {
    let mut thread = [0 as libc::c_char; 64];
    // SAFETY: the calling thread's own name, into a buffer of that size.
    unsafe { libc::pthread_getname_np(libc::pthread_self(), thread.as_mut_ptr(), thread.len()) };
    // SAFETY: pthread_getname_np leaves a NUL-terminated string.
    let thread = unsafe { std::ffi::CStr::from_ptr(thread.as_ptr()) }
        .to_string_lossy()
        .into_owned();
    let clock = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis());
    eprintln!(
        "cs2metal: slow host call {} took {} ms on thread '{}', ended at {}.{:03} (Unix time)",
        name(address),
        took.as_millis(),
        thread,
        clock / 1000,
        clock % 1000
    );
}

/// The trampolines made for guest functions handed to native code, by guest
/// address.
static CALLBACKS: Mutex<Option<std::collections::HashMap<u64, u64>>> = Mutex::new(None);

/// The trampoline that stands for `arg` when it is a guest function; `None`
/// for any other value. A guest address is above the first 4 GiB and below the
/// top of user memory, which filters out most numbers before the lookup. Some
/// of the game's libraries keep their constant strings in executable segments,
/// and the Steam bridge's calls take interface names: a pointer to a C string
/// is not a function.
fn callback(arg: u64) -> Option<u64> {
    if !(1 << 32..1 << 47).contains(&arg) || !crate::gmem::is_guest_code(arg) {
        return None;
    }
    // SAFETY: `arg` is in mapped guest memory, readable on the host (guest
    // code is read by the translator); the string's end is looked for no
    // further than the end of its 4 KiB page.
    if unsafe { c_string_at(arg) } {
        return None;
    }
    let mut cache = CALLBACKS.lock().ok()?;
    let cache = cache.get_or_insert_with(std::collections::HashMap::new);
    if let Some(&t) = cache.get(&arg) {
        return Some(t);
    }
    let t = cs2metal_fex::guest_trampoline(arg);
    if t == 0 {
        eprintln!("cs2metal: no trampoline is left for the guest function {arg:#x}");
        return None;
    }
    eprintln!(
        "cs2metal: a guest function, {arg:#x}, handed to native code runs through a trampoline"
    );
    cache.insert(arg, t);
    Some(t)
}

/// Whether the bytes at `at` are a C string: at least one printable character,
/// then a NUL, all before the end of the 4 KiB page. A function's first bytes
/// are almost never that: the instructions functions start with (`endbr64`,
/// `push`, `sub rsp`, `mov`, `xor`, `ret`, `jmp`) hold a byte that is neither
/// printable nor zero before any zero byte.
///
/// # Safety
///
/// The 4 KiB page that holds `at` must be readable.
unsafe fn c_string_at(at: u64) -> bool {
    let end = (at | 0xfff) + 1;
    let mut p = at;
    while p < end {
        // SAFETY: inside the readable page, by the caller's contract.
        let b = unsafe { std::ptr::read(p as *const u8) };
        match b {
            0 => return p > at,
            b'\t' | b'\n' | b'\r' | 0x20..=0x7e => p += 1,
            _ => return false,
        }
    }
    false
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

/// Whether `CS2METAL_HOSTCALL_TRACE` asks for every host call to be logged.
fn tracing() -> bool {
    static ON: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *ON.get_or_init(|| std::env::var_os("CS2METAL_HOSTCALL_TRACE").is_some())
}

/// The symbol a native function is known by, for the trace.
fn name(address: u64) -> String {
    // SAFETY: Dl_info is plain data; dladdr only reads the loader's tables.
    let mut info: libc::Dl_info = unsafe { std::mem::zeroed() };
    // SAFETY: as above.
    if unsafe { libc::dladdr(address as *const libc::c_void, &mut info) } != 0
        && !info.dli_sname.is_null()
    {
        // SAFETY: dladdr gave a C string.
        let symbol = unsafe { std::ffi::CStr::from_ptr(info.dli_sname) }.to_string_lossy();
        let offset = address.wrapping_sub(info.dli_saddr as u64);
        return if offset == 0 {
            symbol.into_owned()
        } else {
            format!("{symbol}+{offset:#x}")
        };
    }
    format!("{address:#x}")
}

#[cfg(test)]
mod tests {
    use super::{Entries, Entry, Target, c_string_at};

    #[test]
    fn an_entry_is_found_by_its_id_once_published_and_comes_back_as_made() {
        let table = Entries::new(3);
        assert!(table.get(0).is_none(), "nothing is made yet");
        let made = [
            (Target::Function(0x1000), false, false),
            (Target::ProxySlot(7), true, false),
            (Target::Function(0x2000), true, true),
        ];
        for (target, fixed, callbacks) in made {
            let id = table.next().expect("room");
            assert!(table.get(id as u64).is_none(), "not before it is published");
            table.publish(
                id,
                Entry {
                    target,
                    fixed,
                    callbacks,
                },
            );
        }
        for (id, (target, fixed, callbacks)) in made.into_iter().enumerate() {
            let entry = table.get(id as u64).expect("made");
            match (entry.target, target) {
                (Target::Function(a), Target::Function(b))
                | (Target::ProxySlot(a), Target::ProxySlot(b)) => assert_eq!(a, b),
                other => panic!("{other:?}"),
            }
            assert_eq!((entry.fixed, entry.callbacks), (fixed, callbacks));
        }
        assert!(table.next().is_none(), "the table is full");
        assert!(table.get(3).is_none());
        assert!(table.get(u64::MAX).is_none());
    }

    #[test]
    fn entries_are_read_while_others_are_made() {
        let table = Entries::new(4096);
        std::thread::scope(|scope| {
            for _ in 0..4 {
                scope.spawn(|| {
                    for _ in 0..20_000 {
                        let len = table.len.load(std::sync::atomic::Ordering::Acquire) as u64;
                        if len == 0 {
                            continue;
                        }
                        // Every published entry holds the value it was made with.
                        match table.get(len - 1).expect("published").target {
                            Target::Function(address) => assert_eq!(address, 0x1000 + len - 1),
                            Target::ProxySlot(_) => panic!("no proxy was made"),
                        }
                    }
                });
            }
            for id in 0..4096 {
                table.publish(
                    id,
                    Entry {
                        target: Target::Function(0x1000 + id as u64),
                        fixed: false,
                        callbacks: false,
                    },
                );
            }
        });
    }

    /// A page-aligned 4 KiB buffer holding `bytes` at `offset`.
    fn page(offset: usize, bytes: &[u8]) -> (Vec<u8>, u64) {
        let mut buffer = vec![0xccu8; 3 * 4096];
        let base = (buffer.as_ptr() as usize).next_multiple_of(4096) - buffer.as_ptr() as usize;
        buffer[base + offset..base + offset + bytes.len()].copy_from_slice(bytes);
        let at = buffer.as_ptr() as u64 + (base + offset) as u64;
        (buffer, at)
    }

    #[test]
    fn an_interface_name_is_a_string() {
        let (_keep, at) = page(16, b"SteamClient020\0");
        // SAFETY: the buffer's page is readable.
        assert!(unsafe { c_string_at(at) });
    }

    #[test]
    fn function_prologues_are_not_strings() {
        let prologues: [&[u8]; 5] = [
            &[0xf3, 0x0f, 0x1e, 0xfa, 0x55],             // endbr64; push rbp
            &[0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x48], // push r15; push r14; push r13; mov
            &[0x31, 0xc0, 0xc3],                         // xor eax, eax; ret
            &[0x48, 0x83, 0xec, 0x08],                   // sub rsp, 8
            &[0xc3, 0x00],                               // ret
        ];
        for code in prologues {
            let (_keep, at) = page(64, code);
            // SAFETY: as above.
            assert!(!unsafe { c_string_at(at) }, "{code:02x?}");
        }
    }

    #[test]
    fn an_empty_string_or_one_that_runs_off_its_page_is_not_one() {
        let (_keep, at) = page(32, b"\0");
        // SAFETY: as above.
        assert!(!unsafe { c_string_at(at) });
        let (_keep, at) = page(4096 - 4, b"abcd");
        // SAFETY: as above.
        assert!(!unsafe { c_string_at(at) });
    }
}
