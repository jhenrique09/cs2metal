//! The record of the game's Vulkan pipelines, and its replay into Metal's shader
//! cache (docs/SHADER_CACHE_DECISION.md).
//!
//! Fossilize's capture layer, in the host's Vulkan loader, records every
//! pipeline the game creates. A session writes what the record lacks into a
//! part of its own, `cs2.<hash>.<n>.foz`, beside the record it read,
//! `cs2.<hash>.foz`; the hash names the application and device the record was
//! made for. Before a session the parts are merged into the record, and when
//! Metal's cache cannot be trusted the record is replayed: every pipeline is
//! created again, by Fossilize's replayer run from inside the host's bundle, so
//! that Metal's compiler leaves its work in the cache the game reads.
//!
//! A stamp beside the record names what the last replay was made for. Nothing
//! here reads the game's installation; the record is the layer's own files.
//!
//! The driver keeps its conversions of shaders to Metal's shading language in
//! files, in `conversions` in the record's directory. A replay is told of the
//! same directory, so that a new driver's conversions are made before the
//! game needs them (docs/SHADER_CONVERSION_CACHE_DECISION.md).

use std::collections::BTreeMap;
use std::fmt;
use std::io::{self, BufRead, BufReader, Read};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

/// The name the record's files start with, as the host tells the layer.
pub const PREFIX: &str = "cs2";
/// The stamp's file in the record's directory.
pub const STAMP: &str = "warm.json";
/// The replayer's log in the record's directory, kept from the last replay.
pub const REPLAY_LOG: &str = "replay.log";
/// The directory, in the record's, of the driver's conversions of shaders to
/// Metal's shading language, and the variable that names it to the driver, as
/// the host sets it for the game (docs/SHADER_CONVERSION_CACHE_DECISION.md).
pub const CONVERSIONS: &str = "conversions";
pub const CONVERSIONS_VARIABLE: &str = "MVK_CONFIG_SHADER_CONVERSION_CACHE_DIR";
/// The replayer and the merger, as `tools/fossilize-build.sh` names them.
pub const REPLAYER: &str = "fossilize-replay";
pub const MERGER: &str = "fossilize-merge-db";

#[derive(Debug)]
pub enum Error {
    Io(PathBuf, io::Error),
    /// A tool ended with a failure; its last words.
    Tool(String, String),
    /// The driver's manifest names no library this can read.
    Driver(PathBuf, String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::Io(path, e) => write!(f, "{}: {e}", path.display()),
            Error::Tool(tool, why) => write!(f, "{tool} failed: {why}"),
            Error::Driver(path, why) => write!(f, "{}: {why}", path.display()),
        }
    }
}

impl std::error::Error for Error {}

fn io_at(path: &Path) -> impl FnOnce(io::Error) -> Error + '_ {
    move |e| Error::Io(path.to_path_buf(), e)
}

/// A file name of the record: its hash, and its part's number if it is one.
pub fn parse_name(name: &str) -> Option<(String, Option<u32>)> {
    let rest = name
        .strip_prefix(PREFIX)?
        .strip_prefix('.')?
        .strip_suffix(".foz")?;
    let (hash, part) = match rest.split_once('.') {
        Some((hash, part)) => (hash, Some(part.parse::<u32>().ok()?)),
        None => (rest, None),
    };
    (hash.len() == 16 && hash.bytes().all(|b| b.is_ascii_hexdigit()))
        .then(|| (hash.to_string(), part))
}

/// The files of one application and device: the merged record and the parts
/// sessions wrote since.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Group {
    pub hash: String,
    pub record: Option<PathBuf>,
    /// In the order the sessions wrote them.
    pub parts: Vec<PathBuf>,
}

impl Group {
    /// Where the merged record is, or goes.
    pub fn record_path(&self, dir: &Path) -> PathBuf {
        dir.join(format!("{PREFIX}.{}.foz", self.hash))
    }
}

/// The record's directory.
#[derive(Debug, Clone)]
pub struct Record {
    pub dir: PathBuf,
}

impl Record {
    pub fn new(dir: impl Into<PathBuf>) -> Record {
        Record { dir: dir.into() }
    }

    /// The groups in the directory, by hash. A directory that does not exist
    /// holds none.
    pub fn groups(&self) -> Result<Vec<Group>, Error> {
        let mut groups: BTreeMap<String, (Group, Vec<(u32, PathBuf)>)> = BTreeMap::new();
        let entries = match std::fs::read_dir(&self.dir) {
            Ok(entries) => entries,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(e) => return Err(Error::Io(self.dir.clone(), e)),
        };
        for entry in entries {
            let entry = entry.map_err(io_at(&self.dir))?;
            let Some(name) = entry.file_name().to_str().map(str::to_string) else {
                continue;
            };
            let Some((hash, part)) = parse_name(&name) else {
                continue;
            };
            let slot = groups.entry(hash.clone()).or_insert_with(|| {
                (
                    Group {
                        hash,
                        ..Group::default()
                    },
                    Vec::new(),
                )
            });
            match part {
                None => slot.0.record = Some(entry.path()),
                Some(n) => slot.1.push((n, entry.path())),
            }
        }
        Ok(groups
            .into_values()
            .map(|(mut group, mut parts)| {
                parts.sort();
                group.parts = parts.into_iter().map(|(_, p)| p).collect();
                group
            })
            .collect())
    }

    /// Whether anything was ever recorded.
    pub fn is_empty(&self) -> Result<bool, Error> {
        Ok(self.groups()?.is_empty())
    }

    pub fn stamp_path(&self) -> PathBuf {
        self.dir.join(STAMP)
    }

    /// The stamp of the last replay, if there is one that can be read.
    pub fn stamp(&self) -> Option<Stamp> {
        let text = std::fs::read_to_string(self.stamp_path()).ok()?;
        serde_json::from_str(&text).ok()
    }

    pub fn write_stamp(&self, stamp: &Stamp) -> Result<(), Error> {
        let path = self.stamp_path();
        let text = serde_json::to_string_pretty(stamp)
            .map_err(|e| Error::Io(path.clone(), io::Error::other(e)))?;
        let temporary = self.dir.join(format!(".{STAMP}.new"));
        std::fs::write(&temporary, text + "\n").map_err(io_at(&temporary))?;
        std::fs::rename(&temporary, &path).map_err(io_at(&path))
    }

    /// Forgets the last replay, so that the next one replays everything.
    pub fn forget_stamp(&self) -> Result<(), Error> {
        match std::fs::remove_file(self.stamp_path()) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => Err(Error::Io(self.stamp_path(), e)),
            _ => Ok(()),
        }
    }
}

/// What a replay was made for. Metal's cache holds what one compiler made for
/// one GPU of what one driver wrote: when any of these changes, or the cache
/// directory is made again, the cache cannot be trusted.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Stamp {
    /// SHA-256 of the driver library, MoltenVK, which writes the shading
    /// language Metal compiles.
    pub driver: String,
    /// The macOS build, which brings Metal's compiler.
    pub macos: String,
    /// The bundle identifier Metal files the host's cache under.
    pub bundle: String,
    /// The names of the directories in Metal's cache for the bundle, one per
    /// compiler and GPU version.
    pub metal_versions: Vec<String>,
    /// When Metal's cache directory for the bundle was made, in seconds since
    /// the epoch.
    pub metal_created: u64,
}

/// Why the record must be replayed, or that it need not.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Need {
    /// Nothing was recorded yet.
    Empty,
    /// Metal's cache holds what the record makes.
    Ready,
    /// The reason, in a few words.
    Replay(String),
}

/// Compares the last replay's stamp with the current state.
pub fn need(record_empty: bool, last: Option<&Stamp>, current: &Stamp) -> Need {
    if record_empty {
        return Need::Empty;
    }
    let Some(last) = last else {
        return Need::Replay("never replayed".to_string());
    };
    let reason = if last.driver != current.driver {
        "the driver changed"
    } else if last.macos != current.macos {
        "macOS changed"
    } else if last.bundle != current.bundle {
        "the host's bundle changed"
    } else if current.metal_versions.is_empty() {
        "Metal's cache is empty"
    } else if last.metal_created != current.metal_created {
        "Metal's cache was made again"
    } else if current
        .metal_versions
        .iter()
        .any(|v| !last.metal_versions.contains(v))
    {
        "Metal's compiler changed"
    } else {
        return Need::Ready;
    };
    Need::Replay(reason.to_string())
}

/// The library a Vulkan driver manifest names, as the loader resolves it:
/// relative to the manifest's directory.
pub fn driver_library(manifest: &Path) -> Result<PathBuf, Error> {
    let text = std::fs::read_to_string(manifest).map_err(io_at(manifest))?;
    let json: serde_json::Value = serde_json::from_str(&text)
        .map_err(|e| Error::Driver(manifest.to_path_buf(), e.to_string()))?;
    let library = json
        .pointer("/ICD/library_path")
        .and_then(|v| v.as_str())
        .ok_or_else(|| Error::Driver(manifest.to_path_buf(), "no ICD.library_path".to_string()))?;
    let library = Path::new(library);
    Ok(if library.is_absolute() {
        library.to_path_buf()
    } else {
        manifest.parent().unwrap_or(Path::new(".")).join(library)
    })
}

/// SHA-256 of a file, in hexadecimal.
pub fn sha256_file(path: &Path) -> Result<String, Error> {
    let mut file = std::fs::File::open(path).map_err(io_at(path))?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0u8; 1 << 16];
    loop {
        let n = file.read(&mut buffer).map_err(io_at(path))?;
        if n == 0 {
            break;
        }
        hasher.update(&buffer[..n]);
    }
    Ok(hasher
        .finalize()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect())
}

/// What a stamp records of Metal's cache directory for a bundle: the version
/// directories in it, and when it was made. A missing directory has none.
pub fn metal_cache_state(dir: &Path) -> (Vec<String>, u64) {
    let created = std::fs::metadata(dir)
        .and_then(|m| m.created())
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_secs());
    let mut versions: Vec<String> = std::fs::read_dir(dir)
        .map(|entries| {
            entries
                .filter_map(|e| e.ok())
                .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
                .filter_map(|e| e.file_name().to_str().map(str::to_string))
                .collect()
        })
        .unwrap_or_default();
    versions.sort();
    (versions, created)
}

/// The bundle identifier in an `Info.plist`, written as XML.
pub fn bundle_identifier(info_plist: &str) -> Option<String> {
    let key = info_plist.find("<key>CFBundleIdentifier</key>")?;
    let rest = &info_plist[key..];
    let start = rest.find("<string>")? + "<string>".len();
    let end = rest[start..].find("</string>")?;
    Some(rest[start..start + end].trim().to_string())
}

/// One line of the replayer's `--report-progress`: done and total.
pub fn parse_progress(line: &str) -> Option<(u32, u32)> {
    let mut words = line.strip_prefix("fossilize-progress ")?.split_whitespace();
    let done = words.next()?.parse().ok()?;
    let total = words.next()?.parse().ok()?;
    words.next().is_none().then_some((done, total))
}

/// Where the replayer and the merger are.
#[derive(Debug, Clone)]
pub struct Tools {
    pub replayer: PathBuf,
    pub merger: PathBuf,
}

impl Tools {
    /// The tools in a directory: the host's own, inside its bundle, so that
    /// Metal files the replay's work under the host's bundle identifier.
    pub fn in_dir(dir: &Path) -> Tools {
        Tools {
            replayer: dir.join(REPLAYER),
            merger: dir.join(MERGER),
        }
    }
}

/// What a merge did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Merged {
    pub groups: usize,
    pub parts: usize,
}

/// Merges every group's parts into its record. The merged record is written
/// beside it and put in its place in one rename; the parts are removed only
/// then. Must not run while a session records.
pub fn merge(record: &Record, tools: &Tools) -> Result<Merged, Error> {
    let mut merged = Merged::default();
    for group in record.groups()? {
        if group.parts.is_empty() {
            continue;
        }
        let target = group.record_path(&record.dir);
        let temporary = record
            .dir
            .join(format!(".{PREFIX}.{}.merging.foz", group.hash));
        let _ = std::fs::remove_file(&temporary);
        let mut command = Command::new(&tools.merger);
        command.arg(&temporary);
        if let Some(existing) = &group.record {
            command.arg(existing);
        }
        command.args(&group.parts);
        let output = command.output().map_err(io_at(&tools.merger))?;
        if !output.status.success() || !temporary.is_file() {
            let _ = std::fs::remove_file(&temporary);
            return Err(Error::Tool(MERGER.to_string(), last_words(&output.stderr)));
        }
        std::fs::rename(&temporary, &target).map_err(io_at(&target))?;
        for part in &group.parts {
            std::fs::remove_file(part).map_err(io_at(part))?;
        }
        merged.groups += 1;
        merged.parts += group.parts.len();
    }
    Ok(merged)
}

fn last_words(stderr: &[u8]) -> String {
    let text = String::from_utf8_lossy(stderr);
    let lines: Vec<&str> = text.lines().filter(|l| !l.trim().is_empty()).collect();
    let start = lines.len().saturating_sub(3);
    lines[start..].join(" / ")
}

/// How the replayer reaches the driver: the same as the game.
#[derive(Debug, Clone)]
pub struct Driver {
    /// The driver's manifest (`VK_DRIVER_FILES`).
    pub manifest: PathBuf,
    /// The Vulkan loader the host loads; the replayer finds it by name in its
    /// directory.
    pub loader: PathBuf,
}

/// What the replayer's environment is given, and what it must not inherit,
/// for it to reach the driver as the game does. `conversions_set` says that
/// the environment names a directory for the driver's conversions already;
/// what is set stands, as it does for the game.
fn replayer_environment(
    record: &Record,
    driver: &Driver,
    conversions_set: bool,
) -> (Vec<(&'static str, std::ffi::OsString)>, [&'static str; 4]) {
    let loader_dir = driver.loader.parent().unwrap_or(Path::new("/"));
    let mut set: Vec<(&'static str, std::ffi::OsString)> = Vec::new();
    // The driver takes an absolute path only.
    if !conversions_set && record.dir.is_absolute() {
        set.push((CONVERSIONS_VARIABLE, record.dir.join(CONVERSIONS).into()));
    }
    set.extend([
        ("VK_DRIVER_FILES", driver.manifest.clone().into()),
        // The replayer opens the loader by its name, which dyld looks for
        // here last. DYLD_LIBRARY_PATH would find it too, and would then
        // open every library by its name from that directory first: the
        // Vulkan SDK's holds a MoltenVK of its own, which took the place
        // of the driver the manifest names.
        ("DYLD_FALLBACK_LIBRARY_PATH", loader_dir.into()),
        // As the host sets it for the game: Metal compiles several
        // shaders at once.
        (
            "MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION",
            "1".into(),
        ),
    ]);
    (
        set,
        [
            "DYLD_LIBRARY_PATH",
            "VK_ICD_FILENAMES",
            "VK_LOADER_LAYERS_ENABLE",
            "VK_INSTANCE_LAYERS",
        ],
    )
}

/// What a replay did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Replayed {
    pub pipelines: u32,
    pub total: u32,
}

/// Replays every group's record, one after another, on `threads` threads.
/// `progress` hears the pipelines done and the total known so far, which grows
/// as each group starts. The replayer's own words go to `log`.
pub fn replay(
    record: &Record,
    tools: &Tools,
    driver: &Driver,
    threads: usize,
    log: &Path,
    mut progress: impl FnMut(u32, u32),
) -> Result<Replayed, Error> {
    let groups: Vec<PathBuf> = record
        .groups()?
        .into_iter()
        .filter_map(|g| g.record)
        .collect();
    let log_file = std::fs::File::create(log).map_err(io_at(log))?;
    let (set, unset) = replayer_environment(
        record,
        driver,
        std::env::var_os(CONVERSIONS_VARIABLE).is_some(),
    );
    let mut replayed = Replayed::default();
    for path in groups {
        let mut command = Command::new(&tools.replayer);
        for name in unset {
            command.env_remove(name);
        }
        let mut child = command
            .arg(&path)
            .args([
                "--num-threads",
                &threads.max(1).to_string(),
                "--trust-recorded",
                "--report-progress",
            ])
            .envs(set.iter().map(|(name, value)| (name, value)))
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(log_file.try_clone().map_err(io_at(log))?)
            .spawn()
            .map_err(io_at(&tools.replayer))?;
        let before = replayed.pipelines;
        let total_before = replayed.total;
        let mut group_total = 0;
        if let Some(stdout) = child.stdout.take() {
            for line in BufReader::new(stdout).lines() {
                let Ok(line) = line else { break };
                if let Some((done, total)) = parse_progress(&line) {
                    group_total = total;
                    replayed.pipelines = before + done;
                    replayed.total = total_before + total;
                    progress(replayed.pipelines, replayed.total);
                }
            }
        }
        let status = child.wait().map_err(io_at(&tools.replayer))?;
        if !status.success() {
            let text = std::fs::read(log).unwrap_or_default();
            return Err(Error::Tool(REPLAYER.to_string(), last_words(&text)));
        }
        replayed.total = total_before + group_total;
    }
    Ok(replayed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_of_records_and_parts() {
        assert_eq!(
            parse_name("cs2.92dce9156289e05a.foz"),
            Some(("92dce9156289e05a".into(), None))
        );
        assert_eq!(
            parse_name("cs2.92dce9156289e05a.12.foz"),
            Some(("92dce9156289e05a".into(), Some(12)))
        );
        assert_eq!(parse_name("cs2.92dce9156289e05a.x.foz"), None);
        assert_eq!(parse_name("cs2.92dce.foz"), None);
        assert_eq!(parse_name("other.92dce9156289e05a.foz"), None);
        assert_eq!(parse_name("cs2.92dce9156289e05a.foz.tmp"), None);
        assert_eq!(parse_name(".cs2.92dce9156289e05a.merging.foz"), None);
        assert_eq!(parse_name("warm.json"), None);
    }

    #[test]
    fn groups_gather_records_and_parts_in_order() {
        let dir = tempfile::tempdir().expect("tempdir");
        for name in [
            "cs2.aaaaaaaaaaaaaaaa.foz",
            "cs2.aaaaaaaaaaaaaaaa.10.foz",
            "cs2.aaaaaaaaaaaaaaaa.2.foz",
            "cs2.bbbbbbbbbbbbbbbb.1.foz",
            "warm.json",
        ] {
            std::fs::write(dir.path().join(name), b"").expect("write");
        }
        let groups = Record::new(dir.path()).groups().expect("groups");
        assert_eq!(groups.len(), 2);
        assert_eq!(groups[0].hash, "aaaaaaaaaaaaaaaa");
        assert!(groups[0].record.is_some());
        let parts: Vec<_> = groups[0]
            .parts
            .iter()
            .map(|p| p.file_name().expect("name").to_owned())
            .collect();
        assert_eq!(
            parts,
            ["cs2.aaaaaaaaaaaaaaaa.2.foz", "cs2.aaaaaaaaaaaaaaaa.10.foz"]
        );
        assert_eq!(groups[1].record, None);
        assert_eq!(groups[1].parts.len(), 1);
    }

    #[test]
    fn a_missing_directory_is_an_empty_record() {
        let record = Record::new("/nonexistent/cs2metal-shadercache-test");
        assert_eq!(record.groups().expect("groups"), Vec::new());
        assert!(record.is_empty().expect("empty"));
    }

    fn stamp() -> Stamp {
        Stamp {
            driver: "d".into(),
            macos: "26B131".into(),
            bundle: "local.cs2metal.native".into(),
            metal_versions: vec!["16777235_530".into(), "32024".into()],
            metal_created: 100,
        }
    }

    #[test]
    fn a_replay_is_needed_when_anything_it_was_made_for_changes() {
        let last = stamp();
        assert_eq!(need(true, Some(&last), &stamp()), Need::Empty);
        assert_eq!(need(false, Some(&last), &stamp()), Need::Ready);
        assert!(matches!(need(false, None, &stamp()), Need::Replay(_)));
        let changes: [fn(&mut Stamp); 6] = [
            |s| s.driver = "e".into(),
            |s| s.macos = "26C1".into(),
            |s| s.bundle = "local.cs2metal.host".into(),
            |s| s.metal_versions.clear(),
            |s| s.metal_created = 200,
            |s| s.metal_versions.push("32025".into()),
        ];
        for change in changes {
            let mut current = stamp();
            change(&mut current);
            assert!(
                matches!(need(false, Some(&last), &current), Need::Replay(_)),
                "{current:?}"
            );
        }
    }

    #[test]
    fn stamps_are_written_and_read_back() {
        let dir = tempfile::tempdir().expect("tempdir");
        let record = Record::new(dir.path());
        assert_eq!(record.stamp(), None);
        record.write_stamp(&stamp()).expect("write");
        assert_eq!(record.stamp(), Some(stamp()));
        record.forget_stamp().expect("forget");
        assert_eq!(record.stamp(), None);
        record.forget_stamp().expect("forget twice");
        std::fs::write(record.stamp_path(), "not json").expect("write");
        assert_eq!(record.stamp(), None);
    }

    #[test]
    fn the_driver_library_is_found_beside_its_manifest() {
        let dir = tempfile::tempdir().expect("tempdir");
        let manifest = dir.path().join("MoltenVK_icd.json");
        std::fs::write(
            &manifest,
            r#"{"ICD": {"library_path": "../lib/libMoltenVK.dylib"}}"#,
        )
        .expect("write");
        assert_eq!(
            driver_library(&manifest).expect("library"),
            dir.path().join("../lib/libMoltenVK.dylib")
        );
        std::fs::write(
            &manifest,
            r#"{"ICD": {"library_path": "/abs/libMoltenVK.dylib"}}"#,
        )
        .expect("write");
        assert_eq!(
            driver_library(&manifest).expect("library"),
            PathBuf::from("/abs/libMoltenVK.dylib")
        );
        std::fs::write(&manifest, r#"{"ICD": {}}"#).expect("write");
        assert!(driver_library(&manifest).is_err());
        std::fs::write(&manifest, "{").expect("write");
        assert!(driver_library(&manifest).is_err());
    }

    #[test]
    fn sha256_of_a_file() {
        let dir = tempfile::tempdir().expect("tempdir");
        let file = dir.path().join("f");
        std::fs::write(&file, b"abc").expect("write");
        assert_eq!(
            sha256_file(&file).expect("hash"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn metal_cache_state_lists_version_directories() {
        let dir = tempfile::tempdir().expect("tempdir");
        assert_eq!(
            metal_cache_state(&dir.path().join("missing")),
            (Vec::new(), 0)
        );
        std::fs::create_dir(dir.path().join("32024")).expect("mkdir");
        std::fs::create_dir(dir.path().join("16777235_530")).expect("mkdir");
        std::fs::write(dir.path().join("a-file"), b"").expect("write");
        let (versions, created) = metal_cache_state(dir.path());
        assert_eq!(versions, ["16777235_530", "32024"]);
        assert!(created > 0);
    }

    #[test]
    fn bundle_identifier_from_info_plist() {
        let plist = "<plist><dict><key>CFBundleExecutable</key><string>cs2metal</string>\n\
                     <key>CFBundleIdentifier</key>\n\t<string>local.cs2metal.native</string></dict></plist>";
        assert_eq!(
            bundle_identifier(plist),
            Some("local.cs2metal.native".into())
        );
        assert_eq!(bundle_identifier("<plist></plist>"), None);
    }

    #[test]
    fn progress_lines() {
        assert_eq!(parse_progress("fossilize-progress 3 313"), Some((3, 313)));
        assert_eq!(parse_progress("fossilize-progress 0 0"), Some((0, 0)));
        assert_eq!(parse_progress("fossilize-progress 3"), None);
        assert_eq!(parse_progress("fossilize-progress 3 4 5"), None);
        assert_eq!(parse_progress("Fossilize INFO: something"), None);
    }

    /// A fake merger: a shell script that concatenates its inputs into its
    /// output, as far as the files' existence goes.
    fn fake_tools(dir: &Path, merger_body: &str, replayer_body: &str) -> Tools {
        use std::os::unix::fs::PermissionsExt;
        for (name, body) in [(MERGER, merger_body), (REPLAYER, replayer_body)] {
            let path = dir.join(name);
            std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).expect("write");
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).expect("chmod");
        }
        Tools::in_dir(dir)
    }

    #[test]
    fn merging_replaces_the_record_and_removes_the_parts() {
        let tools_dir = tempfile::tempdir().expect("tempdir");
        let tools = fake_tools(
            tools_dir.path(),
            r#"out="$1"; shift; cat "$@" > "$out""#,
            "exit 0",
        );
        let dir = tempfile::tempdir().expect("tempdir");
        let record = Record::new(dir.path());
        std::fs::write(dir.path().join("cs2.aaaaaaaaaaaaaaaa.foz"), b"R").expect("write");
        std::fs::write(dir.path().join("cs2.aaaaaaaaaaaaaaaa.1.foz"), b"1").expect("write");
        std::fs::write(dir.path().join("cs2.aaaaaaaaaaaaaaaa.2.foz"), b"2").expect("write");
        std::fs::write(dir.path().join("cs2.bbbbbbbbbbbbbbbb.1.foz"), b"B").expect("write");
        let merged = merge(&record, &tools).expect("merge");
        assert_eq!(
            merged,
            Merged {
                groups: 2,
                parts: 3
            }
        );
        let read = |name: &str| std::fs::read(dir.path().join(name)).expect("read");
        assert_eq!(read("cs2.aaaaaaaaaaaaaaaa.foz"), b"R12");
        assert_eq!(read("cs2.bbbbbbbbbbbbbbbb.foz"), b"B");
        let groups = record.groups().expect("groups");
        assert!(groups.iter().all(|g| g.parts.is_empty()));
        assert_eq!(merge(&record, &tools).expect("again"), Merged::default());
    }

    #[test]
    fn a_failed_merge_keeps_the_parts() {
        let tools_dir = tempfile::tempdir().expect("tempdir");
        let tools = fake_tools(tools_dir.path(), "echo broken >&2; exit 1", "exit 0");
        let dir = tempfile::tempdir().expect("tempdir");
        let record = Record::new(dir.path());
        std::fs::write(dir.path().join("cs2.aaaaaaaaaaaaaaaa.1.foz"), b"1").expect("write");
        let err = merge(&record, &tools).expect_err("fails");
        assert!(err.to_string().contains("broken"), "{err}");
        assert!(dir.path().join("cs2.aaaaaaaaaaaaaaaa.1.foz").is_file());
        assert!(!dir.path().join("cs2.aaaaaaaaaaaaaaaa.foz").exists());
    }

    #[test]
    fn replay_reports_progress_across_groups() {
        let tools_dir = tempfile::tempdir().expect("tempdir");
        let replayer = r#"echo "args $*" >&2; echo "driver $VK_DRIVER_FILES" >&2
echo "fossilize-progress 0 2"; echo "fossilize-progress 1 2"; echo noise; echo "fossilize-progress 2 2""#;
        let tools = fake_tools(tools_dir.path(), "exit 0", replayer);
        let dir = tempfile::tempdir().expect("tempdir");
        std::fs::write(dir.path().join("cs2.aaaaaaaaaaaaaaaa.foz"), b"").expect("write");
        std::fs::write(dir.path().join("cs2.bbbbbbbbbbbbbbbb.foz"), b"").expect("write");
        let record = Record::new(dir.path());
        let driver = Driver {
            manifest: "/m/icd.json".into(),
            loader: "/l/libvulkan.1.dylib".into(),
        };
        let log = dir.path().join(REPLAY_LOG);
        let mut seen = Vec::new();
        let replayed =
            replay(&record, &tools, &driver, 4, &log, |d, t| seen.push((d, t))).expect("replay");
        assert_eq!(
            replayed,
            Replayed {
                pipelines: 4,
                total: 4
            }
        );
        assert_eq!(seen, [(0, 2), (1, 2), (2, 2), (2, 4), (3, 4), (4, 4)]);
        let words = std::fs::read_to_string(&log).expect("log");
        assert!(
            words.contains("--num-threads 4 --trust-recorded --report-progress"),
            "{words}"
        );
        assert!(words.contains("driver /m/icd.json"), "{words}");
    }

    #[test]
    fn the_replayer_takes_the_loader_by_name_and_the_driver_by_its_path() {
        // A shell cannot show it: macOS hands a protected program no DYLD
        // variable.
        let driver = Driver {
            manifest: "/m/icd.json".into(),
            loader: "/sdk/lib/libvulkan.1.dylib".into(),
        };
        let record = Record::new("/data/pipelines");
        let (set, unset) = replayer_environment(&record, &driver, false);
        let value = |name: &str| {
            set.iter()
                .find(|(n, _)| *n == name)
                .map(|(_, v)| v.to_string_lossy().into_owned())
        };
        assert_eq!(value("VK_DRIVER_FILES").as_deref(), Some("/m/icd.json"));
        // Where the loader's name is looked for after everywhere else.
        assert_eq!(
            value("DYLD_FALLBACK_LIBRARY_PATH").as_deref(),
            Some("/sdk/lib")
        );
        // Never the path dyld tries before a library's own: the directory may
        // hold another libMoltenVK.dylib.
        assert_eq!(value("DYLD_LIBRARY_PATH"), None);
        assert!(unset.contains(&"DYLD_LIBRARY_PATH"));
        assert!(unset.contains(&"VK_ICD_FILENAMES"));
        // The driver's conversions go where the game reads them.
        assert_eq!(
            value(CONVERSIONS_VARIABLE).as_deref(),
            Some("/data/pipelines/conversions")
        );
    }

    #[test]
    fn the_replayer_keeps_conversions_where_the_environment_says() {
        let driver = Driver {
            manifest: "/m/icd.json".into(),
            loader: "/l/libvulkan.1.dylib".into(),
        };
        let named = |record: &str, set: bool| {
            replayer_environment(&Record::new(record), &driver, set)
                .0
                .iter()
                .any(|(name, _)| *name == CONVERSIONS_VARIABLE)
        };
        // A directory of the owner's choosing, or none when it is empty,
        // reaches the replayer as it is.
        assert!(!named("/data/pipelines", true));
        // The driver takes no relative path.
        assert!(!named("pipelines", false));
        assert!(named("/data/pipelines", false));
    }

    #[test]
    fn a_failed_replay_is_reported() {
        let tools_dir = tempfile::tempdir().expect("tempdir");
        let tools = fake_tools(tools_dir.path(), "exit 0", "echo 'no device' >&2; exit 1");
        let dir = tempfile::tempdir().expect("tempdir");
        std::fs::write(dir.path().join("cs2.aaaaaaaaaaaaaaaa.foz"), b"").expect("write");
        let driver = Driver {
            manifest: "/m".into(),
            loader: "/l/x".into(),
        };
        let err = replay(
            &Record::new(dir.path()),
            &tools,
            &driver,
            1,
            &dir.path().join("log"),
            |_, _| {},
        )
        .expect_err("fails");
        assert!(err.to_string().contains("no device"), "{err}");
    }
}
