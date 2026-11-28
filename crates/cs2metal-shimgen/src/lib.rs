//! The guest's shim libraries, written without a compiler.
//!
//! cs2metal serves three small x86-64 Linux libraries in place of the game's SDL,
//! the Vulkan loader, and the Steam client library (`guest/shims/*.c`, described
//! in `docs/SDL_BRIDGE.md`, `docs/VULKAN_BRIDGE.md` and
//! `docs/STEAM_BRIDGE_DESIGN.md`). Each exports a list of functions, each a jump
//! through a table its constructor asks the host to fill by name.
//!
//! Two of the lists come from the owner's own files: the functions the game's
//! `libSDL3.so.0` exports ([`sdl_names`]) and those the macOS Steam client
//! library exports ([`steam_names`]), so that no copy of either list is tracked.
//! Building the shims with clang on the owner's Mac (`tools/guest-shims.sh`)
//! needed the Xcode tools; [`write`] produces the same libraries from the lists
//! alone, so the host can make them wherever it runs.

mod macho;
mod write;

/// Mach-O libraries built in memory, for the tests of other crates.
#[cfg(any(test, feature = "test-support"))]
pub use macho::testing;

use std::fmt;

/// Which shim.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    /// `steamclient.so`, for the game's libsteam_api.so.
    Steam,
    /// `libSDL3.so.0`, for the game's SDL.
    Sdl,
    /// `libvulkan.so.1`, for the Vulkan loader.
    Vulkan,
}

impl Kind {
    pub const ALL: [Kind; 3] = [Kind::Steam, Kind::Sdl, Kind::Vulkan];

    /// The shim's soname, which is also its file name.
    pub fn soname(self) -> &'static str {
        match self {
            Kind::Steam => "steamclient.so",
            Kind::Sdl => "libSDL3.so.0",
            Kind::Vulkan => "libvulkan.so.1",
        }
    }

    /// cs2metal's private system call the constructor makes to have the table
    /// filled (`CS2METAL_BIND_*` in the C shims).
    pub fn bind_call(self) -> u32 {
        match self {
            Kind::Steam => 0x4353_0001,
            Kind::Sdl => 0x4353_0002,
            Kind::Vulkan => 0x4353_0003,
        }
    }
}

/// Why names could not be read or a shim written.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Error {
    /// The game's SDL could not be parsed.
    Elf(cs2metal_elf::Error),
    /// The game's SDL has no section headers, so `.text` cannot be told.
    NoSections,
    /// Not a 64-bit Mach-O file.
    NotMachO,
    /// A universal file without an x86-64 or arm64 slice.
    NoSlice,
    /// A Mach-O file without a symbol table.
    NoSymbolTable,
    /// A Mach-O read past the end of the file.
    Truncated,
    /// A name that cannot be a symbol: empty or with a NUL.
    BadName(String),
    /// A name listed twice.
    DuplicateName(String),
    TooManyNames(usize),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Elf(e) => write!(f, "{e}"),
            Self::NoSections => write!(f, "the library has no section headers"),
            Self::NotMachO => write!(f, "not a 64-bit Mach-O library"),
            Self::NoSlice => write!(f, "the universal library has no x86-64 or arm64 slice"),
            Self::NoSymbolTable => write!(f, "the library has no symbol table"),
            Self::Truncated => write!(f, "the library is truncated or malformed"),
            Self::BadName(n) => write!(f, "{n:?} cannot be a symbol name"),
            Self::DuplicateName(n) => write!(f, "{n} is listed twice"),
            Self::TooManyNames(n) => write!(f, "{n} names are too many for one shim"),
        }
    }
}

impl std::error::Error for Error {}

impl From<cs2metal_elf::Error> for Error {
    fn from(e: cs2metal_elf::Error) -> Self {
        Self::Elf(e)
    }
}

/// The functions the game's SDL exports: its defined dynamic symbols in `.text`
/// whose names start with `SDL_`, byte-sorted, each once. The same list as
/// `objdump -T | awk '$4 == ".text" && $NF ~ /^SDL_/' | LC_ALL=C sort -u`, which
/// `tools/sdl-shim-names.sh` used.
pub fn sdl_names(library: &[u8]) -> Result<Vec<String>, Error> {
    let elf = cs2metal_elf::parse(library)?;
    let sections = cs2metal_elf::section_names(library)?.ok_or(Error::NoSections)?;
    let mut names: Vec<String> = elf
        .symbols
        .iter()
        .filter(|s| s.defined && s.name.starts_with("SDL_"))
        .filter(|s| sections.get(usize::from(s.section)).map(String::as_str) == Some(".text"))
        .map(|s| s.name.clone())
        .collect();
    names.sort();
    names.dedup();
    Ok(names)
}

/// The three functions the game's libsteam_api.so also looks up in the client
/// library, which the host answers itself.
pub const STEAM_EXTRA: [&str; 3] = [
    "Steam_IsKnownInterface",
    "Steam_NotifyMissingInterface",
    "Breakpad_SteamSendMiniDump",
];

/// The functions the macOS Steam client library exports (its x86-64 slice, else
/// arm64), byte-sorted, then [`STEAM_EXTRA`]. The same list as
/// `tools/steam-shim-names.sh` made with `nm -gU -arch x86_64`.
pub fn steam_names(library: &[u8]) -> Result<Vec<String>, Error> {
    let mut names = macho::text_exports(library)?;
    names.sort();
    // nm lists a name as often as the symbol table has it; the shim needs it once,
    // and the extras only when the client does not already export them.
    names.dedup();
    for extra in STEAM_EXTRA {
        if !names.iter().any(|n| n == extra) {
            names.push(extra.to_owned());
        }
    }
    Ok(names)
}

/// The Vulkan loader's global entry points, in table order; the host answers
/// every other function through `vkGetInstanceProcAddr` and
/// `vkGetDeviceProcAddr`.
pub const VULKAN_NAMES: [&str; 7] = [
    "vkGetInstanceProcAddr",
    "vkGetDeviceProcAddr",
    "vkCreateInstance",
    "vkEnumerateInstanceExtensionProperties",
    "vkEnumerateInstanceLayerProperties",
    "vkEnumerateInstanceVersion",
    "vk_icdGetInstanceProcAddr",
];

/// The shim of `kind`, exporting `names` in that table order: the bytes of an
/// x86-64 Linux shared object.
pub fn write(kind: Kind, names: &[String]) -> Result<Vec<u8>, Error> {
    write::write(kind, names)
}

#[cfg(test)]
mod tests;
