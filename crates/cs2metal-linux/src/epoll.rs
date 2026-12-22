//! `epoll` on top of `kqueue`.
//!
//! An epoll descriptor is a kqueue descriptor. Each registered descriptor gets a
//! read filter, a write filter, or both, per its event mask; `EPOLLET` becomes
//! `EV_CLEAR` and `EPOLLONESHOT` `EV_ONESHOT`. `epoll_wait` gathers the kqueue
//! events of each descriptor into one Linux `struct epoll_event`, which on x86-64
//! is packed: a 32-bit mask, then the 64-bit user data, 12 bytes in all.
//!
//! The kqueue is driven through `kevent64`, for its `KEVENT_FLAG_IMMEDIATE`:
//! a scan that takes what is ready and never waits. A timeout of zero is not
//! that on macOS: with nothing ready it costs what a wait that ends at once
//! does, 11 microseconds where the immediate scan takes half of one, and the
//! game asks an epoll descriptor a dozen times a frame whether anything is
//! ready (`docs/EPOLL_POLL_MEASUREMENT_2026-12-22.md`). A kqueue takes the
//! events of one `kevent` variant only, so the registrations use it too.

use std::collections::HashMap;
use std::sync::Mutex;

use crate::translate::{EBADF, EFAULT, EINVAL, ENOENT, result};

const EPOLLIN: u32 = 0x1;
const EPOLLPRI: u32 = 0x2;
const EPOLLOUT: u32 = 0x4;
const EPOLLERR: u32 = 0x8;
const EPOLLHUP: u32 = 0x10;
const EPOLLRDHUP: u32 = 0x2000;
const EPOLLONESHOT: u32 = 1 << 30;
const EPOLLET: u32 = 1 << 31;

const CTL_ADD: u64 = 1;
const CTL_DEL: u64 = 2;
const CTL_MOD: u64 = 3;

/// Registrations per epoll descriptor: descriptor to (event mask, user data).
type Interest = HashMap<i32, (u32, u64)>;

static EPOLLS: Mutex<Option<HashMap<i32, Interest>>> = Mutex::new(None);

/// `epoll_create1(flags)`; `epoll_create(size)` too.
pub(crate) fn create(flags: u64) -> i64 {
    // SAFETY: kqueue has no preconditions.
    let kq = unsafe { libc::kqueue() };
    if kq < 0 {
        return result(-1);
    }
    if flags & 0o2000000 != 0 {
        // SAFETY: fcntl on the descriptor just made.
        unsafe { libc::fcntl(kq, libc::F_SETFD, libc::FD_CLOEXEC) };
    }
    if let Ok(mut all) = EPOLLS.lock() {
        all.get_or_insert_with(HashMap::new)
            .insert(kq, Interest::new());
    }
    i64::from(kq)
}

/// `KEVENT_FLAG_IMMEDIATE` of `<sys/event.h>`: the scan returns what is ready
/// now and does not wait.
const IMMEDIATE: libc::c_uint = 0x1;

fn change(fd: i32, filter: i16, flags: u16) -> libc::kevent64_s {
    libc::kevent64_s {
        ident: fd as u64,
        filter,
        flags,
        fflags: 0,
        data: 0,
        udata: 0,
        ext: [0, 0],
    }
}

/// Applies one descriptor's mask to the kqueue: filters it wants are added (or
/// re-enabled), filters it no longer wants are deleted.
fn apply(kq: i32, fd: i32, mask: Option<u32>) -> i64 {
    let mut changes = Vec::new();
    for (filter, wanted) in [
        (libc::EVFILT_READ, EPOLLIN | EPOLLPRI | EPOLLRDHUP),
        (libc::EVFILT_WRITE, EPOLLOUT),
    ] {
        match mask {
            Some(m) if m & wanted != 0 => {
                let mut flags = libc::EV_ADD | libc::EV_ENABLE;
                if m & EPOLLET != 0 {
                    flags |= libc::EV_CLEAR;
                }
                if m & EPOLLONESHOT != 0 {
                    flags |= libc::EV_ONESHOT;
                }
                changes.push(change(fd, filter, flags));
            }
            _ => changes.push(change(fd, filter, libc::EV_DELETE)),
        }
    }
    for c in &changes {
        // SAFETY: one change, no events out. Deleting a filter that was never added
        // fails with ENOENT, which is expected here and ignored.
        let status =
            unsafe { libc::kevent64(kq, c, 1, std::ptr::null_mut(), 0, 0, std::ptr::null()) };
        if status < 0 && c.flags & libc::EV_DELETE == 0 {
            return result(-1);
        }
    }
    0
}

/// `epoll_ctl(epfd, op, fd, event)`.
pub(crate) fn ctl(epfd: i64, op: u64, fd: i64, event: u64) -> i64 {
    let (epfd, fd) = (epfd as i32, fd as i32);
    let Ok(mut all) = EPOLLS.lock() else {
        return EINVAL;
    };
    let Some(interest) = all.as_mut().and_then(|a| a.get_mut(&epfd)) else {
        return EBADF;
    };
    let read_event = || -> Option<(u32, u64)> {
        (event != 0).then(|| {
            // SAFETY: the guest passes a packed struct epoll_event of 12 bytes.
            unsafe {
                (
                    std::ptr::read_unaligned(event as *const u32),
                    std::ptr::read_unaligned((event + 4) as *const u64),
                )
            }
        })
    };
    match op {
        CTL_ADD | CTL_MOD => {
            let Some((mask, data)) = read_event() else {
                return EFAULT;
            };
            if op == CTL_MOD && !interest.contains_key(&fd) {
                return ENOENT;
            }
            let status = apply(epfd, fd, Some(mask));
            if status == 0 {
                interest.insert(fd, (mask, data));
            }
            status
        }
        CTL_DEL => {
            if interest.remove(&fd).is_none() {
                return ENOENT;
            }
            apply(epfd, fd, None)
        }
        _ => EINVAL,
    }
}

/// One scan of the kqueue's events into `out`: with [`IMMEDIATE`], what is
/// ready now; without, a wait of `wait`, or for ever if it is null.
fn scan(
    kq: i32,
    out: &mut [libc::kevent64_s],
    flags: libc::c_uint,
    wait: *const libc::timespec,
) -> i32 {
    // SAFETY: out has room for the events asked for; no changes are passed.
    unsafe {
        libc::kevent64(
            kq,
            std::ptr::null(),
            0,
            out.as_mut_ptr(),
            out.len() as i32,
            flags,
            wait,
        )
    }
}

/// `epoll_wait(epfd, events, maxevents, timeout)`, timeout in milliseconds.
pub(crate) fn wait(epfd: i64, events: u64, max: u64, timeout: i64) -> i64 {
    let epfd = epfd as i32;
    if max == 0 || events == 0 {
        return EINVAL;
    }
    let max = max.min(1024) as usize;
    let mut out: Vec<libc::kevent64_s> = vec![change(0, 0, 0); max * 2];
    // What is ready now, which is all a timeout of zero asks for and all any
    // other needs when something is.
    let ready = scan(epfd, &mut out, IMMEDIATE, std::ptr::null());
    if ready != 0 || timeout == 0 {
        return report(epfd, &out, ready, events, max);
    }
    // The wait ends at this instant of the monotonic clock: macOS ends a
    // timeout an eighth late (`clock::Late`), so each wait asks for what, with
    // that lateness, comes to the time left, and one that times out with time
    // left is made again.
    let now = || crate::clock::now_ns(crate::clock::MONOTONIC).unwrap_or(u64::MAX);
    let end = (timeout >= 0).then(|| now().saturating_add(timeout as u64 * 1_000_000));
    let n = loop {
        let left = end.map(|end| end.saturating_sub(now()));
        let step = crate::clock::ask(left.unwrap_or(0), crate::clock::TIMEOUT);
        let ts = libc::timespec {
            tv_sec: (step / crate::clock::NANOS) as libc::time_t,
            tv_nsec: (step % crate::clock::NANOS) as libc::c_long,
        };
        let wait = if left.is_some() {
            &ts
        } else {
            std::ptr::null()
        };
        let n = scan(epfd, &mut out, 0, wait);
        if n != 0 || left.is_none_or(|left| left == 0) {
            break n;
        }
    };
    report(epfd, &out, n, events, max)
}

/// Writes the `n` kqueue events of `out` at `events` as Linux's, one per
/// descriptor and at most `max`, and returns their number; `n` below zero is
/// the scan's failure, reported from `errno`.
fn report(epfd: i32, out: &[libc::kevent64_s], n: i32, events: u64, max: usize) -> i64 {
    if n < 0 {
        return result(-1);
    }
    let Ok(all) = EPOLLS.lock() else {
        return EINVAL;
    };
    let Some(interest) = all.as_ref().and_then(|a| a.get(&epfd)) else {
        return EBADF;
    };
    // One Linux event per descriptor, in the order kqueue reported them.
    let mut merged: Vec<(i32, u32)> = Vec::new();
    for e in &out[..n as usize] {
        let fd = e.ident as i32;
        let mut mask = match e.filter {
            libc::EVFILT_READ => EPOLLIN,
            libc::EVFILT_WRITE => EPOLLOUT,
            _ => 0,
        };
        if e.flags & libc::EV_EOF != 0 {
            mask |= EPOLLHUP
                | if e.filter == libc::EVFILT_READ {
                    EPOLLRDHUP
                } else {
                    0
                };
        }
        if e.flags & libc::EV_ERROR != 0 {
            mask |= EPOLLERR;
        }
        match merged.iter_mut().find(|(f, _)| *f == fd) {
            Some((_, m)) => *m |= mask,
            None => merged.push((fd, mask)),
        }
    }
    let mut written = 0usize;
    for (fd, mask) in merged.into_iter().take(max) {
        let Some(&(wanted, data)) = interest.get(&fd) else {
            continue;
        };
        let mask = mask & (wanted | EPOLLERR | EPOLLHUP);
        let at = events + 12 * written as u64;
        // SAFETY: the guest passes room for maxevents packed 12-byte structs.
        unsafe {
            std::ptr::write_unaligned(at as *mut u32, mask);
            std::ptr::write_unaligned((at + 4) as *mut u64, data);
        }
        written += 1;
    }
    written as i64
}

/// Forgets an epoll descriptor being closed.
pub(crate) fn close(fd: i64) {
    if let Ok(mut all) = EPOLLS.lock() {
        if let Some(a) = all.as_mut() {
            a.remove(&(fd as i32));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_wait_with_nothing_ready_ends_when_it_was_asked_to() {
        if !crate::clock::timing::as_modelled() {
            return;
        }
        // macOS alone ends a timeout of 8 ms 1 ms late.
        let epfd = create(0);
        assert!(epfd >= 0);
        let mut events = [0u8; 64];
        let late = crate::clock::timing::least_lateness(|| {
            assert_eq!(wait(epfd, events.as_mut_ptr() as u64, 4, 8), 0)
        });
        close(epfd);
        assert!(late < std::time::Duration::from_micros(600), "{late:?}");
        // No wait at all is still none.
        let start = std::time::Instant::now();
        let epfd = create(0);
        assert_eq!(wait(epfd, events.as_mut_ptr() as u64, 4, 0), 0);
        close(epfd);
        assert!(start.elapsed() < std::time::Duration::from_millis(5));
    }

    /// The game asks an epoll descriptor whether anything is ready a dozen
    /// times a frame. The answer must not cost a wait, as `kevent` with a
    /// timeout of zero does when nothing is ready: 11 microseconds on macOS 27
    /// on an M1 Max, where the answer takes under one. The bound is the
    /// machine's own, that same `kevent` asked here: a time in microseconds
    /// held on the Mac it was measured on and not on a virtual one, where
    /// every system call costs more.
    #[test]
    fn asking_what_is_ready_does_not_wait() {
        crate::threads::raise_this_thread();
        let ep = create(0);
        assert!(ep >= 0);
        let mut fds = [0i32; 2];
        // SAFETY: pipe writes two descriptors.
        assert_eq!(unsafe { libc::pipe(fds.as_mut_ptr()) }, 0);
        let mut event = [0u8; 12];
        event[..4].copy_from_slice(&EPOLLIN.to_le_bytes());
        assert_eq!(
            ctl(ep, CTL_ADD, i64::from(fds[0]), event.as_ptr() as u64),
            0
        );
        // The least of many: another thread's work can make any one long.
        fn least(mut ask: impl FnMut()) -> std::time::Duration {
            (0..2000)
                .map(|_| {
                    let start = std::time::Instant::now();
                    ask();
                    start.elapsed()
                })
                .min()
                .expect("2000 tries")
        }
        let mut out = [0u8; 48];
        let answered = least(|| assert_eq!(wait(ep, out.as_mut_ptr() as u64, 4, 0), 0));
        // What the host asked before: a wait that ends at once.
        let none = libc::timespec {
            tv_sec: 0,
            tv_nsec: 0,
        };
        let mut found = [change(0, 0, 0); 4];
        let waited = least(|| {
            // SAFETY: the test's own kqueue, with room for the four events
            // asked for and a timeout that outlives the call.
            let n = unsafe {
                libc::kevent64(
                    ep as i32,
                    std::ptr::null(),
                    0,
                    found.as_mut_ptr(),
                    4,
                    0,
                    &none,
                )
            };
            assert_eq!(n, 0);
        });
        assert!(
            answered < waited,
            "{answered:?} to answer, {waited:?} for a wait that ends at once"
        );
        close(ep);
        // SAFETY: the test's own descriptors.
        unsafe {
            libc::close(fds[0]);
            libc::close(fds[1]);
            libc::close(ep as i32);
        }
    }

    #[test]
    fn epoll_reports_a_readable_pipe_with_its_user_data() {
        let ep = create(0);
        assert!(ep >= 0);
        let mut fds = [0i32; 2];
        // SAFETY: pipe writes two descriptors.
        assert_eq!(unsafe { libc::pipe(fds.as_mut_ptr()) }, 0);
        let mut event = [0u8; 12];
        event[..4].copy_from_slice(&EPOLLIN.to_le_bytes());
        event[4..].copy_from_slice(&0xfeed_u64.to_le_bytes());
        assert_eq!(
            ctl(ep, CTL_ADD, i64::from(fds[0]), event.as_ptr() as u64),
            0
        );

        let mut out = [0u8; 24];
        assert_eq!(wait(ep, out.as_mut_ptr() as u64, 2, 0), 0, "nothing yet");
        // SAFETY: one byte into the pipe.
        unsafe { libc::write(fds[1], [7u8].as_ptr().cast(), 1) };
        assert_eq!(wait(ep, out.as_mut_ptr() as u64, 2, 100), 1);
        assert_eq!(u32::from_le_bytes(out[..4].try_into().expect("4")), EPOLLIN);
        assert_eq!(
            u64::from_le_bytes(out[4..12].try_into().expect("8")),
            0xfeed
        );

        assert_eq!(ctl(ep, CTL_DEL, i64::from(fds[0]), 0), 0);
        assert_eq!(wait(ep, out.as_mut_ptr() as u64, 2, 0), 0, "deleted");
        assert_eq!(
            ctl(ep, CTL_MOD, i64::from(fds[0]), event.as_ptr() as u64),
            ENOENT
        );
        close(ep);
        // SAFETY: the test's own descriptors.
        unsafe {
            libc::close(fds[0]);
            libc::close(fds[1]);
            libc::close(ep as i32);
        }
    }
}
