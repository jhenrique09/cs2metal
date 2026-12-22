//! Keeps FEXCore's translations of guest code from one run to the next
//! (docs/TRANSLATION_CACHE_DECISION.md).
//!
//! FEXCore compiles a block of guest code the first time a thread reaches it,
//! and every run of the game compiles the same blocks again. Its disk cache
//! keeps each translation in a file under a hash of the guest code it was made
//! from, and a later run loads it instead of compiling. Nothing of the guest
//! changes for it: a block is taken from the cache only when the guest's code
//! in memory hashes as the code it was made from did.
//!
//! The launcher asks for it with one variable, `CS2METAL_TRANSLATIONS`, the
//! directory to keep them in. A translation is good for the build of the host
//! that made it, whose translator is linked in, so each build has a directory
//! of its own there, named by the host's identity, and removes the others'.
//!
//! FEXCore maps the files and reads a translation where it lies, so a file
//! that is not in memory costs the thread that asked a read from the disk for
//! one block after another. A thread of this module reads the files through
//! once as the game starts, and they are in memory before most are asked for.

use std::ffi::CString;
use std::path::{Path, PathBuf};

/// The variable that names the directory.
pub(crate) const VARIABLE: &str = "CS2METAL_TRANSLATIONS";

/// Whether `name` is what a build's directory is called: the host's identity,
/// 32 hexadecimal digits in lower case.
fn is_build(name: &str) -> bool {
    name.len() == 32
        && name
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// Where this build keeps its translations, or `None` to keep none: `root` is
/// the variable's value and `id` the host's identity. An unset or empty
/// variable keeps none, and so does a relative path, which would be another
/// directory wherever the game was started from.
pub(crate) fn dir(root: Option<&str>, id: Option<&str>) -> Option<PathBuf> {
    let root = Path::new(root.filter(|r| !r.is_empty())?);
    let id = id.filter(|id| is_build(id))?;
    root.is_absolute().then(|| root.join(id))
}

/// Removes what other builds of the host kept in `root`: every directory
/// named as a build's is, but `keep`. Anything else there is not this
/// module's and stays. Returns how many it removed.
pub(crate) fn remove_others(root: &Path, keep: &str) -> usize {
    let Ok(entries) = std::fs::read_dir(root) else {
        return 0;
    };
    let mut removed = 0;
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(name) = name.to_str() else {
            continue;
        };
        if name == keep || !is_build(name) {
            continue;
        }
        // A link is not followed: only a directory made here is emptied.
        let made_here = entry.file_type().is_ok_and(|kind| kind.is_dir());
        if made_here && std::fs::remove_dir_all(entry.path()).is_ok() {
            removed += 1;
        }
    }
    removed
}

/// How deep under a build's directory its files are looked for: FEXCore keeps
/// them two directories down.
const DEPTH: usize = 4;

/// Reads every file under `dir` through, so that the system holds it in
/// memory, and returns how many bytes that was. A link is not followed, and
/// what cannot be read is left out: this only saves reads later.
pub(crate) fn read_ahead(dir: &Path) -> u64 {
    fn walk(dir: &Path, depth: usize, buffer: &mut [u8]) -> u64 {
        let Ok(entries) = std::fs::read_dir(dir) else {
            return 0;
        };
        let mut bytes = 0;
        for entry in entries.flatten() {
            let Ok(kind) = entry.file_type() else {
                continue;
            };
            if kind.is_dir() && depth > 0 {
                bytes += walk(&entry.path(), depth - 1, buffer);
            } else if kind.is_file() {
                let Ok(mut file) = std::fs::File::open(entry.path()) else {
                    continue;
                };
                while let Ok(n) = std::io::Read::read(&mut file, buffer) {
                    if n == 0 {
                        break;
                    }
                    bytes += n as u64;
                }
            }
        }
        bytes
    }
    walk(dir, DEPTH, &mut vec![0; 1 << 20])
}

/// The directory FEXCore is to keep its translations in, as it takes it: with
/// a slash at the end. Makes the directory, reads what it holds into memory
/// and removes other builds', each on a thread of its own. `None`, with a line on the standard error when the
/// variable asks for a directory that cannot be had, to keep none.
pub(crate) fn prepare() -> Option<CString> {
    let root = std::env::var(VARIABLE).ok();
    root.as_deref().filter(|r| !r.is_empty())?;
    let id = cs2metal_fex::host_id();
    let Some(dir) = dir(root.as_deref(), id.as_deref()) else {
        eprintln!(
            "cs2metal: translations are not kept: {VARIABLE} must be an absolute path, and the host must know its build"
        );
        return None;
    };
    if let Err(error) = std::fs::create_dir_all(&dir) {
        eprintln!(
            "cs2metal: translations are not kept: cannot make {}: {error}",
            dir.display()
        );
        return None;
    }
    let mut path = dir.clone().into_os_string().into_encoded_bytes();
    path.push(b'/');
    let path = CString::new(path).ok()?;
    if let (Some(root), Some(keep)) = (dir.parent().map(Path::to_owned), id) {
        std::thread::spawn(move || remove_others(&root, &keep));
    }
    eprintln!("cs2metal: translations are kept in {}", dir.display());
    std::thread::spawn(move || read_ahead(&dir));
    Some(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    const THIS: &str = "0123456789abcdef0123456789abcdef";
    const OTHER: &str = "fedcba9876543210fedcba9876543210";

    #[test]
    fn a_build_keeps_its_translations_in_a_directory_of_its_own() {
        assert_eq!(
            dir(Some("/data/translations"), Some(THIS)),
            Some(PathBuf::from(format!("/data/translations/{THIS}")))
        );
    }

    #[test]
    fn none_are_kept_without_a_directory_or_a_build() {
        assert_eq!(dir(None, Some(THIS)), None);
        assert_eq!(dir(Some(""), Some(THIS)), None);
        // Relative: another directory wherever the game was started from.
        assert_eq!(dir(Some("translations"), Some(THIS)), None);
        assert_eq!(dir(Some("/data/translations"), None), None);
        // Not an identity: it would name a directory this module would not
        // know as its own, or one outside the root.
        assert_eq!(dir(Some("/data/translations"), Some("../elsewhere")), None);
        assert_eq!(dir(Some("/data/translations"), Some(&THIS[1..])), None);
        assert_eq!(
            dir(Some("/data/translations"), Some(&THIS.to_uppercase())),
            None
        );
    }

    #[test]
    fn what_other_builds_kept_is_removed_and_nothing_else() {
        let root = std::env::temp_dir().join(format!(
            "cs2metal-translations-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        for kept in [THIS, OTHER, "notes"] {
            std::fs::create_dir_all(root.join(kept).join("bucket"))
                .expect("a directory to test with");
            std::fs::write(root.join(kept).join("bucket").join("file"), b"x")
                .expect("a file to test with");
        }
        // A file named as a build's directory is, and a link to a directory:
        // neither was made here.
        let file = "00000000000000000000000000000000";
        std::fs::write(root.join(file), b"x").expect("a file to test with");
        let link = "11111111111111111111111111111111";
        std::os::unix::fs::symlink(root.join("notes"), root.join(link))
            .expect("a link to test with");

        assert_eq!(remove_others(&root, THIS), 1);
        assert!(root.join(THIS).join("bucket").join("file").exists());
        assert!(!root.join(OTHER).exists());
        assert!(root.join("notes").join("bucket").join("file").exists());
        assert!(root.join(file).exists());
        assert!(root.join(link).exists());
        // A root that is not there is nothing to remove.
        assert_eq!(remove_others(&root.join("missing"), THIS), 0);
        std::fs::remove_dir_all(&root).expect("the test directory removed");
    }

    #[test]
    fn every_file_a_build_kept_is_read_and_no_link_is_followed() {
        let root = std::env::temp_dir().join(format!(
            "cs2metal-translations-read-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        let bucket = root.join(THIS).join("options").join("bucket");
        std::fs::create_dir_all(&bucket).expect("a directory to test with");
        // Longer than the buffer it is read with, and an index beside it.
        std::fs::write(bucket.join("translations"), vec![7u8; (1 << 20) + 5])
            .expect("a file to test with");
        std::fs::write(bucket.join("index"), [7u8; 11]).expect("a file to test with");
        // Outside the build's directory, reached only through a link.
        std::fs::create_dir_all(root.join("elsewhere")).expect("a directory to test with");
        std::fs::write(root.join("elsewhere").join("file"), [7u8; 100])
            .expect("a file to test with");
        std::os::unix::fs::symlink(root.join("elsewhere"), root.join(THIS).join("link"))
            .expect("a link to test with");
        std::os::unix::fs::symlink(
            root.join("elsewhere").join("file"),
            bucket.join("linked-file"),
        )
        .expect("a link to test with");

        assert_eq!(read_ahead(&root.join(THIS)), (1 << 20) + 5 + 11);
        // A directory that is not there holds nothing to read.
        assert_eq!(read_ahead(&root.join("missing")), 0);
        std::fs::remove_dir_all(&root).expect("the test directory removed");
    }
}
