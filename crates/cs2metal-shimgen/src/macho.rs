//! The external functions a macOS library defines in `__TEXT,__text`, read from
//! its symbol table: what `nm -gU` lists with type `T`. A universal file is read
//! at its x86-64 slice, else its arm64 one. Every read is bounds-checked;
//! malformed input yields an [`Error`], never a panic.

use crate::Error;

const FAT_MAGIC: u32 = 0xcafe_babe;
const FAT_MAGIC_64: u32 = 0xcafe_babf;
const MH_MAGIC_64: u32 = 0xfeed_facf;
const CPU_TYPE_X86_64: u32 = 0x0100_0007;
const CPU_TYPE_ARM64: u32 = 0x0100_000c;
const LC_SEGMENT_64: u32 = 0x19;
const LC_SYMTAB: u32 = 0x2;
const N_STAB: u8 = 0xe0;
const N_TYPE: u8 = 0x0e;
const N_SECT: u8 = 0x0e;
const N_EXT: u8 = 0x01;
const NLIST_SIZE: usize = 16;
const SECTION_SIZE: usize = 80;
/// Upper bounds against corrupted counts.
const MAX_SLICES: u32 = 64;
const MAX_COMMANDS: u32 = 1 << 16;

fn bytes(data: &[u8], at: usize, len: usize) -> Result<&[u8], Error> {
    at.checked_add(len)
        .and_then(|end| data.get(at..end))
        .ok_or(Error::Truncated)
}

fn le32(data: &[u8], at: usize) -> Result<u32, Error> {
    let b = bytes(data, at, 4)?;
    Ok(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
}

fn be32(data: &[u8], at: usize) -> Result<u32, Error> {
    let b = bytes(data, at, 4)?;
    Ok(u32::from_be_bytes([b[0], b[1], b[2], b[3]]))
}

fn be64(data: &[u8], at: usize) -> Result<u64, Error> {
    let high = u64::from(be32(data, at)?);
    let low = u64::from(be32(data, at.checked_add(4).ok_or(Error::Truncated)?)?);
    Ok((high << 32) | low)
}

fn to_usize(value: u64) -> Result<usize, Error> {
    usize::try_from(value).map_err(|_| Error::Truncated)
}

/// `base + index * size`, failing instead of wrapping.
fn offset(base: usize, index: usize, size: usize) -> Result<usize, Error> {
    index
        .checked_mul(size)
        .and_then(|d| base.checked_add(d))
        .ok_or(Error::Truncated)
}

/// The thin 64-bit image a file holds: the file itself, or its x86-64 slice
/// (else arm64) of a universal file.
fn image(data: &[u8]) -> Result<&[u8], Error> {
    let wide = match be32(data, 0)? {
        FAT_MAGIC => false,
        FAT_MAGIC_64 => true,
        _ => return Ok(data),
    };
    let count = be32(data, 4)?.min(MAX_SLICES) as usize;
    let entry = if wide { 32 } else { 20 };
    let mut slices = Vec::new();
    for i in 0..count {
        let at = offset(8, i, entry)?;
        let cpu = be32(data, at)?;
        let (start, size) = if wide {
            (be64(data, at + 8)?, be64(data, at + 16)?)
        } else {
            (
                u64::from(be32(data, at + 8)?),
                u64::from(be32(data, at + 12)?),
            )
        };
        slices.push((cpu, start, size));
    }
    let chosen = [CPU_TYPE_X86_64, CPU_TYPE_ARM64]
        .iter()
        .find_map(|want| slices.iter().find(|s| s.0 == *want))
        .ok_or(Error::NoSlice)?;
    bytes(data, to_usize(chosen.1)?, to_usize(chosen.2)?)
}

/// The names of the external functions defined in `__TEXT,__text`, without the
/// leading underscore of C names, in symbol table order.
pub fn text_exports(data: &[u8]) -> Result<Vec<String>, Error> {
    let image = image(data)?;
    if le32(image, 0)? != MH_MAGIC_64 {
        return Err(Error::NotMachO);
    }
    let commands = le32(image, 16)?.min(MAX_COMMANDS);
    // Section numbers count from 1 over every segment's sections, in order.
    let mut text_sections = Vec::new();
    let mut section_number = 0u32;
    let mut symtab = None;
    let mut at = 32usize;
    for _ in 0..commands {
        let command = le32(image, at)?;
        let size = le32(image, at + 4)? as usize;
        if size < 8 {
            return Err(Error::Truncated);
        }
        match command {
            LC_SEGMENT_64 => {
                let sections = le32(image, at + 64)? as usize;
                for s in 0..sections {
                    let header = bytes(image, offset(at + 72, s, SECTION_SIZE)?, SECTION_SIZE)?;
                    section_number = section_number.saturating_add(1);
                    if fixed_name(&header[0..16]) == b"__text"
                        && fixed_name(&header[16..32]) == b"__TEXT"
                    {
                        text_sections.push(section_number);
                    }
                }
            }
            LC_SYMTAB => {
                symtab = Some((
                    le32(image, at + 8)? as usize,
                    le32(image, at + 12)? as usize,
                    le32(image, at + 16)? as usize,
                    le32(image, at + 20)? as usize,
                ));
            }
            _ => {}
        }
        at = at.checked_add(size).ok_or(Error::Truncated)?;
    }
    let (symoff, nsyms, stroff, strsize) = symtab.ok_or(Error::NoSymbolTable)?;
    let strings = bytes(image, stroff, strsize)?;
    let mut names = Vec::new();
    for i in 0..nsyms {
        let entry = bytes(image, offset(symoff, i, NLIST_SIZE)?, NLIST_SIZE)?;
        let (kind, section) = (entry[4], entry[5]);
        if kind & N_STAB != 0 || kind & N_EXT == 0 || kind & N_TYPE != N_SECT {
            continue;
        }
        if !text_sections.contains(&u32::from(section)) {
            continue;
        }
        let strx = u32::from_le_bytes([entry[0], entry[1], entry[2], entry[3]]) as usize;
        let tail = strings.get(strx..).ok_or(Error::Truncated)?;
        let end = tail.iter().position(|&b| b == 0).ok_or(Error::Truncated)?;
        let name = String::from_utf8_lossy(&tail[..end]);
        names.push(name.strip_prefix('_').unwrap_or(&name).to_owned());
    }
    Ok(names)
}

/// A fixed-size, NUL-padded name field.
fn fixed_name(field: &[u8]) -> &[u8] {
    let end = field.iter().position(|&b| b == 0).unwrap_or(field.len());
    &field[..end]
}

#[cfg(any(test, feature = "test-support"))]
pub mod testing {
    //! Thin and universal Mach-O files built in memory, for tests.

    use super::*;

    pub const X86_64: u32 = CPU_TYPE_X86_64;
    pub const ARM64: u32 = CPU_TYPE_ARM64;
    /// `n_type` of an external symbol defined in a section.
    pub const EXTERNAL: u8 = N_SECT | N_EXT;

    /// A thin 64-bit library with a `__TEXT,__text` section (number 1) and a
    /// `__DATA,__data` section (number 2), and these symbols: (name, n_type,
    /// n_sect).
    pub fn thin(cpu: u32, symbols: &[(&str, u8, u8)]) -> Vec<u8> {
        let segment_size = 72 + SECTION_SIZE * 2;
        let symtab_size = 24;
        let commands_end = 32 + segment_size + symtab_size;
        let mut strings = vec![0u8];
        let mut nlist = Vec::new();
        for (name, kind, sect) in symbols {
            let strx = strings.len() as u32;
            strings.extend_from_slice(name.as_bytes());
            strings.push(0);
            nlist.extend_from_slice(&strx.to_le_bytes());
            nlist.extend_from_slice(&[*kind, *sect, 0, 0]);
            nlist.extend_from_slice(&0u64.to_le_bytes());
        }
        let symoff = commands_end;
        let stroff = symoff + nlist.len();
        let mut out = Vec::new();
        for word in [
            MH_MAGIC_64,
            cpu,
            0,
            6,
            2,
            (segment_size + symtab_size) as u32,
            0,
            0,
        ] {
            out.extend_from_slice(&word.to_le_bytes());
        }
        out.extend_from_slice(&LC_SEGMENT_64.to_le_bytes());
        out.extend_from_slice(&(segment_size as u32).to_le_bytes());
        out.extend_from_slice(&[0u8; 56]);
        out.extend_from_slice(&2u32.to_le_bytes());
        out.extend_from_slice(&0u32.to_le_bytes());
        for (sect, seg) in [("__text", "__TEXT"), ("__data", "__DATA")] {
            let mut header = vec![0u8; SECTION_SIZE];
            header[..sect.len()].copy_from_slice(sect.as_bytes());
            header[16..16 + seg.len()].copy_from_slice(seg.as_bytes());
            out.extend_from_slice(&header);
        }
        for word in [
            LC_SYMTAB,
            symtab_size as u32,
            symoff as u32,
            symbols.len() as u32,
            stroff as u32,
            strings.len() as u32,
        ] {
            out.extend_from_slice(&word.to_le_bytes());
        }
        out.extend_from_slice(&nlist);
        out.extend_from_slice(&strings);
        out
    }

    /// A universal file of these slices: (cpu type, image).
    pub fn fat(slices: &[(u32, Vec<u8>)]) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend_from_slice(&FAT_MAGIC.to_be_bytes());
        out.extend_from_slice(&(slices.len() as u32).to_be_bytes());
        let mut at = 8 + 20 * slices.len();
        for (cpu, image) in slices {
            for word in [*cpu, 0, at as u32, image.len() as u32, 0] {
                out.extend_from_slice(&word.to_be_bytes());
            }
            at += image.len();
        }
        for (_, image) in slices {
            out.extend_from_slice(image);
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::testing::*;
    use super::*;

    #[test]
    fn only_external_functions_in_text_are_listed() {
        let file = thin(
            X86_64,
            &[
                ("_Steam_A", EXTERNAL, 1),
                ("_local_one", N_SECT, 1),
                ("_data_one", EXTERNAL, 2),
                ("_undefined", N_EXT, 0),
                ("_stab", 0x24, 1),
                ("_Steam_B", EXTERNAL, 1),
            ],
        );
        assert_eq!(text_exports(&file).expect("parses"), ["Steam_A", "Steam_B"]);
    }

    #[test]
    fn a_universal_file_is_read_at_its_x86_64_slice_else_arm64() {
        let intel = thin(X86_64, &[("_Intel", EXTERNAL, 1)]);
        let arm = thin(ARM64, &[("_Arm", EXTERNAL, 1)]);
        let both = fat(&[(ARM64, arm.clone()), (X86_64, intel)]);
        assert_eq!(text_exports(&both).expect("parses"), ["Intel"]);
        let arm_only = fat(&[(ARM64, arm)]);
        assert_eq!(text_exports(&arm_only).expect("parses"), ["Arm"]);
        let neither = fat(&[(7, thin(7, &[]))]);
        assert_eq!(text_exports(&neither), Err(Error::NoSlice));
    }

    #[test]
    fn malformed_input_is_an_error_never_a_panic() {
        let file = fat(&[(
            X86_64,
            thin(X86_64, &[("_A", EXTERNAL, 1), ("_B", EXTERNAL, 1)]),
        )]);
        for len in 0..file.len() {
            let _ = text_exports(&file[..len]);
        }
        for at in 0..file.len() {
            for flip in [0x01, 0x80, 0xff] {
                let mut bad = file.clone();
                bad[at] ^= flip;
                let _ = text_exports(&bad);
            }
        }
        assert_eq!(text_exports(b"not a library at all"), Err(Error::NotMachO));
    }
}
