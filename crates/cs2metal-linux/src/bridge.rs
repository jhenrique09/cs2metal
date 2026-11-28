//! The entries the SDL, Vulkan, and Steam bridges hand the guest, on either host.
//!
//! Under Rosetta 2 they are the loader's GS-switching thunks
//! ([`cs2metal_loader::Bridge`]). On the native arm64 host they are host call
//! entries ([`crate::hostcall`]): guest code that reaches the native function
//! through FEXCore's thunk instruction, and, for callbacks the guest hands to a
//! native library, FEXCore trampolines that run the guest function nested.

use std::collections::HashMap;

use cs2metal_loader::{Error, PROXY_SLOTS, Result};

use crate::hostcall::{self, Target};

/// The entries one bridge has made.
#[derive(Debug)]
pub(crate) enum Bridge {
    Rosetta(cs2metal_loader::Bridge),
    Native(Native),
}

/// The native host's entries, one per target and kind.
#[derive(Debug, Default)]
pub(crate) struct Native {
    host: HashMap<(u64, bool), u64>,
    guest: HashMap<u64, u64>,
    proxy_vtable: Option<&'static [u64]>,
}

fn made(entry: u64) -> Result<u64> {
    if entry == 0 {
        Err(Error::Map(std::io::Error::from(
            std::io::ErrorKind::OutOfMemory,
        )))
    } else {
        Ok(entry)
    }
}

impl Bridge {
    pub(crate) fn new() -> Result<Self> {
        if crate::native::available() {
            Ok(Self::Native(Native::default()))
        } else {
            cs2metal_loader::Bridge::new().map(Self::Rosetta)
        }
    }

    /// The entry guest code calls to reach the host function at `target`.
    pub(crate) fn host(&mut self, target: u64) -> Result<u64> {
        match self {
            Self::Rosetta(b) => b.host(target),
            Self::Native(n) => n.host(target, false),
        }
    }

    /// As [`Bridge::host`], with the return fixup applied to what it returns.
    pub(crate) fn host_fixed(&mut self, target: u64) -> Result<u64> {
        match self {
            Self::Rosetta(b) => b.host_fixed(target),
            Self::Native(n) => n.host(target, true),
        }
    }

    /// An entry that counts its calls in the word at `counter`, then goes on to
    /// `entry`.
    pub(crate) fn counted(&mut self, entry: u64, counter: u64) -> Result<u64> {
        match self {
            Self::Rosetta(b) => b.counted(entry, counter),
            Self::Native(_) => made(hostcall::counted(entry, counter)),
        }
    }

    /// An entry that calls `before` with the first argument, then goes on to
    /// `entry`. The native host records no commands on the guest's side, which
    /// is what this serves, so there it is not made.
    pub(crate) fn preceded(&mut self, before: u64, entry: u64) -> Result<u64> {
        match self {
            Self::Rosetta(b) => b.preceded(before, entry),
            Self::Native(_) => Err(Error::ForeignHost),
        }
    }

    /// The vtable of guest proxies of host C++ objects.
    pub(crate) fn proxy_vtable(&mut self) -> Result<u64> {
        match self {
            Self::Rosetta(b) => b.proxy_vtable(),
            Self::Native(n) => n.proxy_vtable(),
        }
    }

    /// The address host code calls to reach the guest function at `target`.
    pub(crate) fn guest(&mut self, target: u64) -> Result<u64> {
        match self {
            Self::Rosetta(b) => b.guest(target),
            Self::Native(n) => n.guest(target),
        }
    }
}

impl Native {
    fn host(&mut self, target: u64, fixed: bool) -> Result<u64> {
        if let Some(&e) = self.host.get(&(target, fixed)) {
            return Ok(e);
        }
        // Fixed entries are the Steam bridge's, whose client library keeps
        // guest hooks and calls them later.
        let e = made(hostcall::make_with(Target::Function(target), fixed, fixed))?;
        self.host.insert((target, fixed), e);
        Ok(e)
    }

    fn guest(&mut self, target: u64) -> Result<u64> {
        if let Some(&e) = self.guest.get(&target) {
            return Ok(e);
        }
        let e = made(cs2metal_fex::guest_trampoline(target))?;
        self.guest.insert(target, e);
        Ok(e)
    }

    fn proxy_vtable(&mut self) -> Result<u64> {
        if let Some(table) = self.proxy_vtable {
            return Ok(table.as_ptr() as u64);
        }
        let mut slots = Vec::with_capacity(PROXY_SLOTS as usize);
        for n in 0..PROXY_SLOTS {
            slots.push(made(hostcall::make_with(Target::ProxySlot(n), true, true))?);
        }
        let table: &'static [u64] = Box::leak(slots.into_boxed_slice());
        self.proxy_vtable = Some(table);
        Ok(table.as_ptr() as u64)
    }
}

/// Installs the fixup fixed entries apply, on whichever host this is.
pub(crate) fn set_return_fixup(fixup: extern "C" fn(u64) -> u64) {
    cs2metal_loader::set_return_fixup(fixup);
    hostcall::set_return_fixup(fixup);
}
