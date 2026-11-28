//! The guest's clocks, read without macOS thread data.
//!
//! Everything here is *neutral* in the bridge's sense (docs/ARCHITECTURE.md): it
//! may run in the guest domain, with GS at the guest's control block, because it
//! reads no thread-specific data, takes no lock, allocates nothing, and cannot
//! panic. That is what lets the guest read the time through the vDSO
//! ([`crate::vdso`]) and through the system call entry's fast path without the
//! two GS switches a host call costs.
//!
//! One function answers every reader of a clock: the vDSO, the `clock_gettime`,
//! `gettimeofday`, and `time` system calls, and the absolute timeouts of `futex`
//! and `clock_nanosleep`. A deadline the guest computed from one of them is then
//! compared with the same clock.
//!
//! - The monotonic clocks are `mach_absolute_time`, which does not advance while
//!   the Mac sleeps, as Linux's `CLOCK_MONOTONIC` does not. `CLOCK_BOOTTIME` is
//!   `mach_continuous_time`, which does.
//! - The wall clock is `gettimeofday`, whose usual path reads the page the kernel
//!   shares with every process.
//! - The processor-time clocks need the thread's own state and are not answered
//!   here: [`now_ns`] returns `None` and the caller asks libSystem, in the host
//!   domain.
//!
//! A test runs these with GS at a block of poison words
//! (`cs2metal_loader::probe_neutral`), which is how "reads no thread data" is
//! known rather than assumed.

use std::sync::atomic::{AtomicU32, Ordering};

/// Linux clock ids.
pub(crate) const REALTIME: u64 = 0;
pub(crate) const MONOTONIC: u64 = 1;
pub(crate) const PROCESS_CPUTIME: u64 = 2;
pub(crate) const THREAD_CPUTIME: u64 = 3;
const MONOTONIC_RAW: u64 = 4;
const REALTIME_COARSE: u64 = 5;
const MONOTONIC_COARSE: u64 = 6;
const BOOTTIME: u64 = 7;

pub(crate) const NANOS: u64 = 1_000_000_000;

/// `mach_timebase_info_data_t`.
#[repr(C)]
struct Timebase {
    numer: u32,
    denom: u32,
}

unsafe extern "C" {
    fn mach_absolute_time() -> u64;
    fn mach_continuous_time() -> u64;
    fn mach_timebase_info(info: *mut Timebase) -> libc::c_int;
}

/// The ratio of nanoseconds to Mach time units; zero until [`init`].
static NUMER: AtomicU32 = AtomicU32::new(0);
static DENOM: AtomicU32 = AtomicU32::new(0);

/// Reads the Mach time base and calls each clock once, so that nothing is left to
/// look up the first time neutral code reads one. Call it in the host domain,
/// before the guest starts.
pub(crate) fn init() {
    let mut info = Timebase { numer: 0, denom: 0 };
    // SAFETY: mach_timebase_info fills the struct it is given.
    let status = unsafe { mach_timebase_info(&mut info) };
    let (numer, denom) = if status == 0 && info.numer != 0 && info.denom != 0 {
        (info.numer, info.denom)
    } else {
        (1, 1)
    };
    NUMER.store(numer, Ordering::Relaxed);
    DENOM.store(denom, Ordering::Relaxed);
    for clock in [REALTIME, MONOTONIC, BOOTTIME] {
        let _ = now_ns(clock);
    }
}

/// Mach time units as nanoseconds. Under Rosetta 2 they are nanoseconds already.
fn scale(ticks: u64) -> u64 {
    let (numer, denom) = (NUMER.load(Ordering::Relaxed), DENOM.load(Ordering::Relaxed));
    if numer == denom {
        // Also before `init`, when both are zero.
        return ticks;
    }
    (u128::from(ticks) * u128::from(numer) / u128::from(denom.max(1))) as u64
}

/// The Linux clock `clock` in nanoseconds, or `None` for a clock this module does
/// not answer: the processor-time clocks, and ids Linux does not have. Neutral.
pub(crate) fn now_ns(clock: u64) -> Option<u64> {
    match clock {
        MONOTONIC | MONOTONIC_RAW | MONOTONIC_COARSE => {
            // SAFETY: mach_absolute_time has no preconditions.
            Some(scale(unsafe { mach_absolute_time() }))
        }
        BOOTTIME => {
            // SAFETY: mach_continuous_time has no preconditions.
            Some(scale(unsafe { mach_continuous_time() }))
        }
        REALTIME | REALTIME_COARSE => {
            let mut now = libc::timeval {
                tv_sec: 0,
                tv_usec: 0,
            };
            // SAFETY: gettimeofday fills the struct it is given; no time zone asked.
            if unsafe { libc::gettimeofday(&mut now, std::ptr::null_mut()) } != 0 {
                return None;
            }
            Some(
                (now.tv_sec.max(0) as u64)
                    .wrapping_mul(NANOS)
                    .wrapping_add(now.tv_usec.max(0) as u64 * 1000),
            )
        }
        _ => None,
    }
}

/// How late macOS ends a timed wait of a thread that is not real-time, on
/// purpose, to let timers fire together: a share of the wait, up to a most.
///
/// Measured on an M1 Max with macOS 27.2, 28 November 2026, on a thread of the
/// user-interactive class, to within a few microseconds: `nanosleep` ends a
/// quarter of the wait late and at most 5 ms (a sleep of 16 ms takes 20), and
/// the timeouts of `__ulock_wait2`, `kevent`, and `poll` an eighth and at most
/// 1 ms. Linux ends them within tens of microseconds, and the game counts on
/// it: it sends each of its commands to arrive 5 ms before the server's tick.
#[derive(Clone, Copy)]
pub(crate) struct Late {
    shift: u32,
    most: u64,
}

/// `nanosleep`.
pub(crate) const SLEEP: Late = Late {
    shift: 2,
    most: 5_000_000,
};

/// The timeouts of `__ulock_wait2` and `kevent`.
pub(crate) const TIMEOUT: Late = Late {
    shift: 3,
    most: 1_000_000,
};

/// How long to ask macOS to wait for so that the wait ends `left` nanoseconds
/// from now: what, with the lateness macOS adds, comes to `left`. Never zero
/// for a `left` that is not, and never more than `left`, so a caller that asks
/// again for what is left when it wakes ends on time whatever macOS added.
/// Neutral.
pub(crate) const fn ask(left: u64, late: Late) -> u64 {
    let asked = left - left / ((1 << late.shift) + 1);
    if asked >> late.shift >= late.most {
        left - late.most
    } else {
        asked
    }
}

/// Writes `ns` as a Linux `struct timespec` at `out`.
///
/// # Safety
///
/// `out` must point at 16 writable bytes.
pub(crate) unsafe fn write_timespec(out: u64, ns: u64) {
    // SAFETY: the caller's contract; two 64-bit words on both systems.
    unsafe {
        std::ptr::write_unaligned(
            out as *mut [i64; 2],
            [(ns / NANOS) as i64, (ns % NANOS) as i64],
        );
    }
}

/// What the tests of timed waits in other modules share.
#[cfg(test)]
pub(crate) mod timing {
    use std::time::{Duration, Instant};

    const ASKED: Duration = Duration::from_millis(8);

    /// The least time over 8 ms that `wait`, a wait of 8 ms, took in 24
    /// tries: the least, because another thread's work, or a moment when macOS
    /// throttles the process, can make any one late (eight tries were seen
    /// all late on a loaded machine).
    /// The calling thread is first given the class guest threads run at
    /// (`threads::raise_this_thread`).
    pub(crate) fn least_lateness(mut wait: impl FnMut()) -> Duration {
        super::init();
        crate::threads::raise_this_thread();
        (0..24)
            .map(|_| {
                let start = Instant::now();
                wait();
                let took = start.elapsed();
                assert!(took >= ASKED, "ended early, after {took:?}");
                took - ASKED
            })
            .min()
            .expect("24 tries")
    }

    /// Whether macOS ends this process's waits as `Late` models them, which
    /// plain sleeps of 8 ms show: in the middle, a quarter of the wait, 2 ms,
    /// late. macOS gives a process it throttles a larger share (seen on 28
    /// November 2026 for one started by a background agent: half, and widely
    /// scattered), which the model does not cover and a game in front never
    /// gets; the tests of lateness then say so and check nothing.
    pub(crate) fn as_modelled() -> bool {
        crate::threads::raise_this_thread();
        let mut plain: Vec<Duration> = (0..9)
            .map(|_| {
                let start = Instant::now();
                std::thread::sleep(ASKED);
                start.elapsed().saturating_sub(ASKED)
            })
            .collect();
        plain.sort();
        let middle = plain[plain.len() / 2];
        let modelled = middle <= Duration::from_micros(2_600);
        if !modelled {
            eprintln!(
                "macOS ends a sleep of 8 ms {middle:?} late here, past the model: not checked"
            );
        }
        modelled
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_is_asked_for_and_the_lateness_come_to_the_wait() {
        for late in [SLEEP, TIMEOUT] {
            for left in [1, 2, 9, 1_000, 40_000, 1_000_000, 2_000_000, 16_000_000] {
                let asked = ask(left, late);
                assert!(asked >= 1 && asked <= left, "{left}: {asked}");
                let ends = asked + (asked >> late.shift).min(late.most);
                assert!(ends.abs_diff(left) <= 1 << late.shift, "{left}: {ends}");
            }
            // Past the most macOS adds, the wait is short by exactly that.
            for left in [100_000_000, 3_000_000_000] {
                assert_eq!(ask(left, late), left - late.most);
            }
        }
        // The sleep of 16 ms that took 20: asked for as 12.8 ms.
        assert_eq!(ask(16_000_000, SLEEP), 12_800_000);
        assert_eq!(ask(0, SLEEP), 0);
    }

    #[test]
    fn the_monotonic_clocks_advance_and_the_wall_clock_is_todays() {
        init();
        let first = now_ns(MONOTONIC).expect("monotonic");
        std::thread::sleep(std::time::Duration::from_millis(20));
        let second = now_ns(MONOTONIC).expect("monotonic");
        let elapsed = second - first;
        assert!(
            (15_000_000..2_000_000_000).contains(&elapsed),
            "20 ms read as {elapsed} ns"
        );
        assert!(now_ns(MONOTONIC_RAW).expect("raw") >= second);
        assert!(now_ns(BOOTTIME).is_some());

        let wall = now_ns(REALTIME).expect("realtime") / NANOS;
        let system = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("clock")
            .as_secs();
        assert!(
            (system - 2..=system + 2).contains(&wall),
            "{wall} vs {system}"
        );
        assert_eq!(
            now_ns(REALTIME_COARSE).map(|ns| ns / NANOS / 10),
            Some(wall / 10)
        );
    }

    #[test]
    fn the_processor_time_clocks_are_left_to_the_host() {
        assert_eq!(now_ns(PROCESS_CPUTIME), None);
        assert_eq!(now_ns(THREAD_CPUTIME), None);
        assert_eq!(now_ns(11), None);
        // A dynamic clock id, as pthread_getcpuclockid makes: negative as an int.
        assert_eq!(now_ns(-6i32 as u32 as u64), None);
    }

    #[test]
    fn a_timespec_is_seconds_and_nanoseconds() {
        let mut out = [0i64; 2];
        // SAFETY: out is 16 writable bytes.
        unsafe { write_timespec(std::ptr::from_mut(&mut out) as u64, 3 * NANOS + 7) };
        assert_eq!(out, [3, 7]);
    }

    /// The clocks read no macOS thread data: they run with GS at a block of
    /// poison words, which following or changing would show.
    #[cfg(target_arch = "x86_64")]
    #[test]
    fn the_clocks_are_neutral() {
        extern "C" fn read(clock: u64) -> u64 {
            let mut sum = 0u64;
            for _ in 0..1000 {
                sum = sum.wrapping_add(now_ns(clock).unwrap_or(0) & 1);
            }
            let _ = sum;
            now_ns(clock).unwrap_or(0)
        }
        init();
        for clock in [REALTIME, MONOTONIC, BOOTTIME] {
            let value = cs2metal_loader::probe_neutral(read, clock).expect("neutral");
            assert_ne!(value, 0, "clock {clock}");
        }
    }
}
