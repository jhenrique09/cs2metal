//! Guest memory on 16 KiB host pages, for the native arm64 host.
//!
//! A Linux x86-64 guest maps memory at 4 KiB granularity: its ELF segments are
//! 4 KiB-aligned and ld.so maps each at its own 4 KiB-aligned address and file
//! offset. A native arm64 process has 16 KiB pages. So this module keeps the
//! guest's view, every mapped 4 KiB page and its protection, in a table of its
//! own, and makes host mappings that hold it:
//!
//! - A mapping whose address, length, and file offset are all 16 KiB-aligned,
//!   and that does not share a host page with another, is a host mapping of the
//!   same kind.
//! - Anything else is made by copying: the host pages it touches are anonymous
//!   memory, and a file's bytes are read into place.
//! - A host page's protection is the union of the guest protections of its
//!   4 KiB pages, without execute: translated code needs only to read guest code.
//!   A guest page that should fault but shares a host page with one that should
//!   not, does not fault.
//! - A host page is mapped exactly while one of its guest pages is.
//!
//! Every change to memory that held or may hold guest code drops FEXCore's
//! translations of it.

use std::collections::BTreeMap;
use std::sync::Mutex;

use crate::translate::{self, EEXIST, EINVAL, ENOMEM};

pub(crate) const GUEST_PAGE: u64 = 4096;
pub(crate) const HOST_PAGE: u64 = 16384;

const PROT_READ: u8 = 1;
const PROT_WRITE: u8 = 2;
const PROT_EXEC: u8 = 4;

/// Linux's mmap flags, as the guest gives them.
mod flag {
    pub const SHARED: u64 = 0x01;
    pub const PRIVATE: u64 = 0x02;
    pub const FIXED: u64 = 0x10;
    pub const ANONYMOUS: u64 = 0x20;
    pub const NORESERVE: u64 = 0x4000;
    pub const FIXED_NOREPLACE: u64 = 0x100000;
}

/// The guest's mapped pages: start -> (end, protection), non-overlapping, in
/// 4 KiB units of address.
#[derive(Debug, Default)]
pub(crate) struct Map {
    ranges: BTreeMap<u64, (u64, u8)>,
}

fn down(v: u64, a: u64) -> u64 {
    v & !(a - 1)
}

fn up(v: u64, a: u64) -> u64 {
    v.div_ceil(a) * a
}

impl Map {
    /// Removes `[start, end)` from the table, splitting ranges at its edges.
    /// Returns what it held, as (start, end, prot).
    fn remove(&mut self, start: u64, end: u64) -> Vec<(u64, u64, u8)> {
        let mut removed = Vec::new();
        let first = self
            .ranges
            .range(..start)
            .next_back()
            .filter(|(_, (e, _))| *e > start)
            .map(|(&s, _)| s)
            .unwrap_or(start);
        let keys: Vec<u64> = self.ranges.range(first..end).map(|(&k, _)| k).collect();
        for s in keys {
            let Some((e, p)) = self.ranges.remove(&s) else {
                continue;
            };
            if s < start {
                self.ranges.insert(s, (start, p));
            }
            if e > end {
                self.ranges.insert(end, (e, p));
            }
            removed.push((s.max(start), e.min(end), p));
        }
        removed
    }

    fn insert(&mut self, start: u64, end: u64, prot: u8) {
        self.remove(start, end);
        self.ranges.insert(start, (end, prot));
    }

    /// Whether any of `[start, end)` is mapped.
    fn any(&self, start: u64, end: u64) -> bool {
        self.overlapping(start, end).next().is_some()
    }

    fn overlapping(&self, start: u64, end: u64) -> impl Iterator<Item = (u64, u64, u8)> + '_ {
        let first = self
            .ranges
            .range(..start)
            .next_back()
            .filter(|(_, (e, _))| *e > start)
            .map(|(&s, _)| s)
            .unwrap_or(start);
        self.ranges
            .range(first..end)
            .map(|(&s, &(e, p))| (s, e, p))
            .filter(move |&(s, e, _)| s < end && e > start)
    }

    /// Whether all of `[start, end)` is mapped.
    fn covers(&self, start: u64, end: u64) -> bool {
        let mut at = start;
        for (s, e, _) in self.overlapping(start, end) {
            if s > at {
                return false;
            }
            at = at.max(e);
        }
        at >= end
    }

    /// The union of the guest protections in the host page at `page`.
    fn host_prot(&self, page: u64) -> Option<u8> {
        let mut prot = None;
        for (_, _, p) in self.overlapping(page, page + HOST_PAGE) {
            prot = Some(prot.unwrap_or(0) | p);
        }
        prot
    }

    /// The protection of the guest page at `addr`, if mapped.
    fn prot_at(&self, addr: u64) -> Option<u8> {
        self.overlapping(addr, addr + 1).next().map(|(_, _, p)| p)
    }

    /// The executable range `addr` is in, as (start, end, whether the guest
    /// may write to it): one mapping, or the part of one that a change of
    /// protection left.
    fn code_range(&self, addr: u64) -> Option<(u64, u64, bool)> {
        self.overlapping(addr, addr + 1)
            .next()
            .filter(|&(_, _, p)| p & PROT_EXEC != 0)
            .map(|(s, e, p)| (s, e, p & PROT_WRITE != 0))
    }
}

static MAP: Mutex<Option<Map>> = Mutex::new(None);

/// Whether `addr` is in a guest page mapped executable: guest code, which
/// native code must not be handed to call.
pub(crate) fn is_guest_code(addr: u64) -> bool {
    MAP.lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .as_ref()
        .and_then(|m| m.prot_at(addr))
        .is_some_and(|p| p & PROT_EXEC != 0)
}

/// The executable guest range `addr` is in, as (start, end, whether the guest
/// may write to it), for the translator, which reads guest code only inside
/// the range it is told. `None` when the address is not executable guest
/// memory, and also while another thread changes the table: the translator
/// asks with its own lock held, the one a change of the table takes to drop
/// translations, so waiting here could wait for ever.
pub(crate) fn code_range(addr: u64) -> Option<(u64, u64, bool)> {
    let guard = match MAP.try_lock() {
        Ok(guard) => guard,
        Err(std::sync::TryLockError::Poisoned(poisoned)) => poisoned.into_inner(),
        Err(std::sync::TryLockError::WouldBlock) => return None,
    };
    guard.as_ref()?.code_range(addr)
}

fn with_map<T>(f: impl FnOnce(&mut Map) -> T) -> T {
    let mut guard = MAP
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    f(guard.get_or_insert_with(Map::default))
}

fn host_prot(prot: u8) -> libc::c_int {
    let mut p = 0;
    if prot & PROT_READ != 0 || prot & PROT_EXEC != 0 {
        p |= libc::PROT_READ;
    }
    if prot & PROT_WRITE != 0 {
        p |= libc::PROT_READ | libc::PROT_WRITE;
    }
    p
}

/// Sets each host page in `[start, end)` to the union of its guest pages'
/// protections, and unmaps those that no guest page holds any more. The host
/// pages wholly inside the range all hold what the change just made, `inside`
/// (a protection, or `None` for unmapped), and are set with one call; only the
/// two at the edges are looked at one by one. A range of a gigabyte is two
/// lookups and three system calls, not sixty-five thousand.
fn settle(map: &Map, start: u64, end: u64, inside: Option<u8>) {
    let one = |page: u64| {
        // SAFETY: a host page of the guest's own memory, which this module owns.
        unsafe {
            match map.host_prot(page) {
                Some(p) => {
                    libc::mprotect(page as *mut _, HOST_PAGE as usize, host_prot(p));
                }
                None => {
                    libc::munmap(page as *mut _, HOST_PAGE as usize);
                }
            }
        }
    };
    let first = down(start, HOST_PAGE);
    let last = up(end, HOST_PAGE);
    let (inner_lo, inner_hi) = (up(start, HOST_PAGE), down(end, HOST_PAGE));
    if inner_lo >= inner_hi {
        let mut page = first;
        while page < last {
            one(page);
            page += HOST_PAGE;
        }
        return;
    }
    if first < inner_lo {
        one(first);
    }
    if inner_hi < last {
        one(inner_hi);
    }
    let len = (inner_hi - inner_lo) as usize;
    // SAFETY: host pages wholly inside the guest range just changed.
    unsafe {
        match inside {
            Some(p) => {
                libc::mprotect(inner_lo as *mut _, len, host_prot(p));
            }
            None => {
                libc::munmap(inner_lo as *mut _, len);
            }
        }
    }
}

/// Drops FEXCore's translations of the guest code in `[start, end)`: the parts
/// mapped executable, the only ones it can have translated.
fn invalidate_code(map: &Map, start: u64, end: u64) {
    for (s, e, p) in map.overlapping(start, end) {
        if p & PROT_EXEC != 0 {
            let (s, e) = (s.max(start), e.min(end));
            crate::native::invalidate(s, e - s);
        }
    }
}

/// Reads `len` bytes of `fd` at `offset` to `addr`; zeroes what lies past the
/// end of the file. False if the read failed.
fn read_into(fd: libc::c_int, addr: u64, len: u64, offset: u64) -> bool {
    let mut done = 0u64;
    while done < len {
        // SAFETY: the range is writable guest memory this module just prepared.
        let n = unsafe {
            libc::pread(
                fd,
                (addr + done) as *mut _,
                (len - done) as usize,
                (offset + done) as libc::off_t,
            )
        };
        if n < 0 {
            return false;
        }
        if n == 0 {
            // SAFETY: as above.
            unsafe { std::ptr::write_bytes((addr + done) as *mut u8, 0, (len - done) as usize) };
            break;
        }
        done += n as u64;
    }
    true
}

/// Makes `[start, end)` writable anonymous host memory, keeping what other
/// guest mappings hold in the host pages it shares with them.
fn prepare_copy(map: &Map, start: u64, end: u64) -> Result<(), i64> {
    let mut page = down(start, HOST_PAGE);
    while page < end {
        let whole = page >= start && page + HOST_PAGE <= end;
        let shared = map.host_prot(page).is_some();
        // A kept page may be a file mapping, and reading a file into a mapping
        // of the same file deadlocks the kernel on the file's lock: the page
        // becomes anonymous memory holding the same bytes first.
        // Only the guest pages that are mapped are kept: a host page of a file
        // mapping may reach past the end of the file, where reading faults.
        let mut kept = Vec::new();
        if shared && !whole {
            // SAFETY: a mapped host page; protections are set again by settle.
            unsafe { libc::mprotect(page as *mut _, HOST_PAGE as usize, libc::PROT_READ) };
            for (s, e, _) in map.overlapping(page, page + HOST_PAGE) {
                let (s, e) = (s.max(page), e.min(page + HOST_PAGE));
                let mut bytes = vec![0u8; (e - s) as usize];
                // SAFETY: a mapped guest page, readable now.
                unsafe {
                    std::ptr::copy_nonoverlapping(s as *const u8, bytes.as_mut_ptr(), bytes.len())
                };
                kept.push((s, bytes));
            }
        }
        // SAFETY: the host page belongs to the guest range being mapped, or to a
        // guest mapping whose contents are put back just after.
        let ok = unsafe {
            libc::mmap(
                page as *mut _,
                HOST_PAGE as usize,
                libc::PROT_READ | libc::PROT_WRITE,
                libc::MAP_PRIVATE | libc::MAP_ANON | libc::MAP_FIXED,
                -1,
                0,
            ) != libc::MAP_FAILED
        };
        if ok {
            for (at, bytes) in kept {
                // SAFETY: inside the fresh anonymous page, writable.
                unsafe {
                    std::ptr::copy_nonoverlapping(bytes.as_ptr(), at as *mut u8, bytes.len())
                };
            }
        }
        if !ok {
            return Err(translate::result(-1));
        }
        page += HOST_PAGE;
    }
    Ok(())
}

/// `mmap(addr, len, prot, flags, fd, offset)` with Linux values.
pub(crate) fn mmap(addr: u64, len: u64, prot: u64, flags: u64, fd: i64, offset: u64) -> i64 {
    if len == 0 || offset % GUEST_PAGE != 0 {
        return EINVAL;
    }
    let len = up(len, GUEST_PAGE);
    let prot = (prot & 7) as u8;
    let anonymous = flags & flag::ANONYMOUS != 0;
    let shared = flags & flag::SHARED != 0 && flags & flag::PRIVATE == 0;
    let fixed = flags & (flag::FIXED | flag::FIXED_NOREPLACE) != 0;
    let fd = if anonymous { -1 } else { fd as libc::c_int };
    if fixed && addr % GUEST_PAGE != 0 {
        return EINVAL;
    }
    with_map(|map| {
        if flags & flag::FIXED_NOREPLACE != 0 && map.any(addr, addr + len) {
            return EEXIST;
        }
        // A host file mapping must not reach past the host page that holds the
        // end of the file: pages wholly beyond it fault, where the guest's 4 KiB
        // pages up to the end of the last one read as zero. The page holding the
        // end reads as zero past it, on both.
        let within_file = anonymous || {
            // SAFETY: fstat writes into the zeroed struct.
            let mut st: libc::stat = unsafe { std::mem::zeroed() };
            // SAFETY: as above.
            (unsafe { libc::fstat(fd, &mut st) } == 0)
                && u64::try_from(st.st_size)
                    .is_ok_and(|size| offset + up(len, HOST_PAGE) <= up(size, HOST_PAGE))
        };
        let direct = (!fixed
            || (addr % HOST_PAGE == 0
                && len % HOST_PAGE == 0
                && !map.any(down(addr, HOST_PAGE), up(addr + len, HOST_PAGE))))
            && (anonymous || (offset % HOST_PAGE == 0 && within_file));
        if shared && !direct {
            // A shared mapping cannot be a copy.
            eprintln!(
                "cs2metal: a shared mapping of {len:#x} bytes at offset {offset:#x} does not fit 16 KiB pages"
            );
            return EINVAL;
        }
        let at = if direct {
            let mut host_flags = if shared {
                libc::MAP_SHARED
            } else {
                libc::MAP_PRIVATE
            };
            if anonymous {
                host_flags |= libc::MAP_ANON;
            }
            if fixed {
                host_flags |= libc::MAP_FIXED;
            }
            if flags & flag::NORESERVE != 0 {
                host_flags |= libc::MAP_NORESERVE;
            }
            // A hint the host cannot honor at 16 KiB is no hint.
            let hint = if fixed || addr % HOST_PAGE == 0 {
                addr
            } else {
                0
            };
            // SAFETY: a mapping the guest asked for; MAP_FIXED only over a range
            // no guest mapping shares a host page with.
            let m = unsafe {
                libc::mmap(
                    hint as *mut _,
                    up(len, HOST_PAGE) as usize,
                    host_prot(prot),
                    host_flags,
                    fd,
                    offset as libc::off_t,
                )
            };
            if m == libc::MAP_FAILED {
                return translate::result(-1);
            }
            m as u64
        } else {
            let at = if fixed {
                addr
            } else {
                // SAFETY: a fresh anonymous reservation.
                let m = unsafe {
                    libc::mmap(
                        std::ptr::null_mut(),
                        up(len, HOST_PAGE) as usize,
                        libc::PROT_READ | libc::PROT_WRITE,
                        libc::MAP_PRIVATE | libc::MAP_ANON,
                        -1,
                        0,
                    )
                };
                if m == libc::MAP_FAILED {
                    return translate::result(-1);
                }
                m as u64
            };
            if let Err(e) = prepare_copy(map, at, at + len) {
                return e;
            }
            if anonymous {
                // SAFETY: prepared above, writable.
                unsafe { std::ptr::write_bytes(at as *mut u8, 0, len as usize) };
            } else if !read_into(fd, at, len, offset) {
                return translate::result(-1);
            }
            at
        };
        if !anonymous && std::env::var_os("CS2METAL_MAPS").is_some() {
            let mut path = vec![0u8; libc::PATH_MAX as usize];
            // SAFETY: F_GETPATH writes at most PATH_MAX bytes.
            if unsafe { libc::fcntl(fd, libc::F_GETPATH, path.as_mut_ptr()) } == 0 {
                let end = path.iter().position(|&b| b == 0).unwrap_or(0);
                eprintln!(
                    "cs2metal: map {at:#x}-{:#x} offset {offset:#x} {}{}",
                    at + len,
                    String::from_utf8_lossy(&path[..end]),
                    if direct { "" } else { " (copied)" }
                );
            }
        }
        invalidate_code(map, at, at + len);
        map.insert(at, at + len, prot);
        settle(map, at, at + len, Some(prot));
        at as i64
    })
}

/// `munmap(addr, len)`.
pub(crate) fn munmap(addr: u64, len: u64) -> i64 {
    if addr % GUEST_PAGE != 0 || len == 0 {
        return EINVAL;
    }
    let len = up(len, GUEST_PAGE);
    with_map(|map| {
        invalidate_code(map, addr, addr + len);
        map.remove(addr, addr + len);
        settle(map, addr, addr + len, None);
        0
    })
}

/// `mprotect(addr, len, prot)`.
pub(crate) fn mprotect(addr: u64, len: u64, prot: u64) -> i64 {
    if addr % GUEST_PAGE != 0 {
        return EINVAL;
    }
    let len = up(len, GUEST_PAGE);
    let prot = (prot & 7) as u8;
    with_map(|map| {
        if !map.covers(addr, addr + len) {
            return ENOMEM;
        }
        invalidate_code(map, addr, addr + len);
        map.insert(addr, addr + len, prot);
        settle(map, addr, addr + len, Some(prot));
        0
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_table_splits_and_merges_ranges() {
        let mut m = Map::default();
        m.insert(0x10000, 0x20000, 3);
        m.insert(0x14000, 0x15000, 1);
        assert_eq!(m.prot_at(0x13000), Some(3));
        assert_eq!(m.prot_at(0x14000), Some(1));
        assert_eq!(m.prot_at(0x15000), Some(3));
        assert!(m.covers(0x10000, 0x20000));
        m.remove(0x12000, 0x13000);
        assert!(!m.covers(0x10000, 0x20000));
        assert!(m.any(0x12000, 0x14000));
        assert!(!m.any(0x12000, 0x13000));
        assert_eq!(m.host_prot(0x10000), Some(3));
        m.remove(0x10000, 0x20000);
        assert_eq!(m.host_prot(0x10000), None);
    }

    #[test]
    fn the_translator_is_told_the_whole_of_an_executable_mapping() {
        let mut m = Map::default();
        m.insert(0x7000_0000_0000, 0x7000_0003_0000, PROT_READ | PROT_EXEC);
        m.insert(0x7000_0003_0000, 0x7000_0004_0000, PROT_READ);
        m.insert(
            0x7000_0004_0000,
            0x7000_0005_0000,
            PROT_READ | PROT_WRITE | PROT_EXEC,
        );
        // A block that crosses pages of one mapping lies in one range.
        assert_eq!(
            m.code_range(0x7000_0001_2345),
            Some((0x7000_0000_0000, 0x7000_0003_0000, false))
        );
        // Memory the guest may write to is said to be: code made at run time.
        assert_eq!(
            m.code_range(0x7000_0004_0000),
            Some((0x7000_0004_0000, 0x7000_0005_0000, true))
        );
        // Not code, and not mapped.
        assert_eq!(m.code_range(0x7000_0003_0000), None);
        assert_eq!(m.code_range(0x7000_0005_0000), None);
        // What a change of protection left of a mapping is a range of its own.
        m.insert(0x7000_0001_0000, 0x7000_0002_0000, PROT_READ);
        assert_eq!(
            m.code_range(0x7000_0000_0fff),
            Some((0x7000_0000_0000, 0x7000_0001_0000, false))
        );
        assert_eq!(m.code_range(0x7000_0001_0000), None);
    }

    #[test]
    fn the_translator_is_not_made_to_wait_for_the_table() {
        // A thread that changes the table holds it while it drops
        // translations, which waits for the translator: the translator's
        // question must come back at once, without an answer.
        let held = MAP
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        assert_eq!(code_range(0x7000_0000_0000), None);
        drop(held);
    }

    /// Only where host pages are 16 KiB: in an x86-64 process, with 4 KiB
    /// pages, a mapping need not start on a 16 KiB boundary, and settling it
    /// would unmap its neighbors.
    #[cfg(target_arch = "aarch64")]
    #[test]
    fn segments_four_kib_apart_share_a_host_page() {
        // A file of four pages, 0..4 each filled with its index.
        let dir = std::env::temp_dir().join(format!("cs2metal-gmem-{}", std::process::id()));
        std::fs::create_dir_all(&dir).expect("temp dir");
        let path = dir.join("pages");
        let data: Vec<u8> = (0..4u8).flat_map(|i| [i + 1; 4096]).collect();
        std::fs::write(&path, &data).expect("write");
        let file = std::fs::File::open(&path).expect("open");
        let fd = std::os::fd::AsRawFd::as_raw_fd(&file) as i64;
        // As ld.so does: reserve the span, then map two segments in place.
        let base = mmap(0, 0x8000, 1, flag::PRIVATE, fd, 0);
        assert!(base > 0, "reserve: {base}");
        let base = base as u64;
        let second = mmap(
            base + 0x1000,
            0x1000,
            3,
            flag::PRIVATE | flag::FIXED,
            fd,
            0x3000,
        );
        assert_eq!(second, (base + 0x1000) as i64);
        // SAFETY: both pages were just mapped readable.
        let (a, b) = unsafe { (*(base as *const u8), *((base + 0x1000) as *const u8)) };
        assert_eq!((a, b), (1, 4));
        assert_eq!(with_map(|m| m.prot_at(base + 0x1000)), Some(3));
        assert_eq!(mprotect(base + 0x1000, 0x1000, 1), 0);
        assert_eq!(with_map(|m| m.prot_at(base + 0x1000)), Some(1));
        assert_eq!(munmap(base, 0x8000), 0);
        assert_eq!(with_map(|m| m.prot_at(base)), None);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
