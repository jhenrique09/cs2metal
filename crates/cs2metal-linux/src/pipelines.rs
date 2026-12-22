//! Records the game's Vulkan pipelines, so that they can be compiled again
//! before a match needs them (docs/SHADER_CACHE_DECISION.md).
//!
//! The recorder is Fossilize's capture layer, `VK_LAYER_fossilize`, in the
//! macOS Vulkan loader the host loads: it sees every shader and pipeline the
//! game creates on its way to MoltenVK and writes what it has not seen before
//! into a database of its own. Nothing of the guest is changed or read by the
//! host for it; the layer sits between the host's loader and the driver.
//!
//! The launcher asks for it with two variables:
//!
//! - `CS2METAL_PIPELINE_LAYER`, the directory of the layer's manifest,
//!   `VkLayer_fossilize.json`;
//! - `CS2METAL_PIPELINE_CACHE`, the directory of the database.
//!
//! With both, the loader is told where the layer is and to enable it, and the
//! layer where to write. Each session appends what is new to a file of its own
//! (`cs2.<hash>.<n>.foz`) beside the database the launcher merged them into
//! (`cs2.<hash>.foz`), which the layer reads to skip what is known.
//!
//! The same directory holds what the driver keeps of its own work: its
//! conversions of the game's shaders to Metal's shading language, in
//! `conversions` (docs/SHADER_CONVERSION_CACHE_DECISION.md). They need no
//! layer, only `CS2METAL_PIPELINE_CACHE`.

use std::path::{Path, PathBuf};

/// The layer's name, as its manifest declares it.
pub(crate) const LAYER: &str = "VK_LAYER_fossilize";
/// The name the database files start with, in the database directory.
pub(crate) const PREFIX: &str = "cs2";
/// The directory of the driver's shader conversions, in the database
/// directory.
pub(crate) const CONVERSIONS: &str = "conversions";
/// The variable that names that directory to the driver
/// (`tools/moltenvk/shader-conversion-cache.patch`).
pub(crate) const CONVERSIONS_VARIABLE: &str = "MVK_CONFIG_SHADER_CONVERSION_CACHE_DIR";

/// Where the driver is to keep its conversions of shaders, or `None` to leave
/// its environment as it is: `cache` is `CS2METAL_PIPELINE_CACHE`, and `set`
/// whether the environment names a directory to the driver already. What is
/// set stands, and set to nothing it keeps no conversions; the driver takes an
/// absolute path only.
pub(crate) fn conversions_dir(cache: Option<&str>, set: bool) -> Option<PathBuf> {
    if set {
        return None;
    }
    let cache = Path::new(cache.filter(|c| !c.is_empty())?);
    cache.is_absolute().then(|| cache.join(CONVERSIONS))
}

/// What the environment must hold for the loader to run the capture layer, or
/// why it will not: `layer` and `cache` are the two variables' values, `get`
/// reads the variables already set.
pub(crate) fn recording_environment(
    layer: Option<&str>,
    cache: Option<&str>,
    get: impl Fn(&str) -> Option<String>,
) -> Result<Vec<(&'static str, String)>, String> {
    let (layer, cache) = match (layer, cache) {
        (None, None) => return Ok(Vec::new()),
        (Some(l), Some(c)) if !l.is_empty() && !c.is_empty() => (l, c),
        _ => {
            return Err(
                "CS2METAL_PIPELINE_LAYER and CS2METAL_PIPELINE_CACHE go together".to_string(),
            );
        }
    };
    if !Path::new(layer).join("VkLayer_fossilize.json").is_file() {
        return Err(format!("no VkLayer_fossilize.json in {layer}"));
    }
    let joined = |name: &str, value: &str, separator: char| match get(name) {
        Some(old) if !old.is_empty() => {
            if old.split(separator).any(|part| part == value) {
                old
            } else {
                format!("{value}{separator}{old}")
            }
        }
        _ => value.to_string(),
    };
    Ok(vec![
        ("VK_ADD_LAYER_PATH", joined("VK_ADD_LAYER_PATH", layer, ':')),
        (
            "VK_LOADER_LAYERS_ENABLE",
            joined("VK_LOADER_LAYERS_ENABLE", LAYER, ','),
        ),
        (
            "FOSSILIZE_DUMP_PATH",
            Path::new(cache).join(PREFIX).to_string_lossy().into_owned(),
        ),
    ])
}

/// Sets the host environment for the capture layer, when the launcher asks for
/// it. Runs before the host loads the Vulkan loader, which reads it once; both
/// SDL's start and the Vulkan bridge's call it, and it acts the first time.
pub(crate) fn prepare() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(prepare_once);
}

fn prepare_once() {
    let layer = std::env::var("CS2METAL_PIPELINE_LAYER").ok();
    let cache = std::env::var("CS2METAL_PIPELINE_CACHE").ok();
    // Apart from the recording: the driver's files are each written whole and
    // need neither the layer nor the record's lock.
    let set = std::env::var_os(CONVERSIONS_VARIABLE).is_some();
    if let Some(dir) = conversions_dir(cache.as_deref(), set) {
        match std::fs::create_dir_all(&dir) {
            // SAFETY: the host environment, before any thread reads it; the
            // guest's is separate.
            Ok(()) => unsafe { std::env::set_var(CONVERSIONS_VARIABLE, &dir) },
            Err(e) => eprintln!(
                "cs2metal: shader conversions are not kept: {}: {e}",
                dir.display()
            ),
        }
    }
    match recording_environment(layer.as_deref(), cache.as_deref(), |name| {
        std::env::var(name).ok()
    }) {
        Ok(vars) if vars.is_empty() => {}
        Ok(vars) => {
            let cache = cache.unwrap_or_default();
            if let Err(e) = std::fs::create_dir_all(&cache) {
                eprintln!("cs2metal: pipelines are not recorded: {cache}: {e}");
                return;
            }
            // Held until the process ends: no merge or replay touches the
            // record while this session may write to it.
            match lock(Path::new(&cache), Lock::Shared) {
                Ok(Some(file)) => {
                    static HELD: std::sync::OnceLock<std::fs::File> = std::sync::OnceLock::new();
                    let _ = HELD.set(file);
                }
                Ok(None) => {
                    eprintln!(
                        "cs2metal: pipelines are not recorded: the record is being merged or replayed"
                    );
                    return;
                }
                Err(e) => {
                    eprintln!("cs2metal: pipelines are not recorded: {cache}: {e}");
                    return;
                }
            }
            for (name, value) in vars {
                // SAFETY: the host environment, before any thread reads it;
                // the guest's is separate.
                unsafe { std::env::set_var(name, value) };
            }
            eprintln!("cs2metal: recording pipelines into {cache}");
        }
        Err(why) => eprintln!("cs2metal: pipelines are not recorded: {why}"),
    }
}

/// A creation of pipelines that took at least this long compiled shaders for
/// Metal while a frame waited, rather than finding them in Metal's cache.
pub(crate) const SLOW: std::time::Duration = std::time::Duration::from_millis(50);
/// Slow creations named one by one, before only the summaries go on.
const NAMED: u32 = 40;
/// How often the summary is written, while creations come.
const SUMMARY_PERIOD: std::time::Duration = std::time::Duration::from_secs(60);

/// What the session's pipeline creations cost so far.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub(crate) struct Creations {
    pub pipelines: u64,
    pub slow: u32,
    pub slow_time: std::time::Duration,
    pub longest: std::time::Duration,
    last_summary: Option<std::time::Instant>,
    summarized: u64,
}

impl Creations {
    /// Counts one call that created `count` pipelines in `took`, and returns
    /// the lines to write: the call when it was slow, among the first ones,
    /// and a summary at most once a period.
    pub(crate) fn add(
        &mut self,
        count: u32,
        took: std::time::Duration,
        now: std::time::Instant,
        clock_millis: u128,
    ) -> Vec<String> {
        let mut lines = Vec::new();
        self.pipelines += u64::from(count);
        if took >= SLOW {
            self.slow += 1;
            self.slow_time += took;
            if self.slow <= NAMED {
                lines.push(format!(
                    "cs2metal: pipelines: {count} created in {} ms at {}.{:03} (Unix time), compiled for Metal{}",
                    took.as_millis(),
                    clock_millis / 1000,
                    clock_millis % 1000,
                    if self.slow == NAMED { "; from here on only the summaries" } else { "" }
                ));
            }
        }
        self.longest = self.longest.max(took);
        let due = self
            .last_summary
            .is_none_or(|last| now.duration_since(last) >= SUMMARY_PERIOD);
        if due && self.pipelines != self.summarized {
            self.last_summary = Some(now);
            self.summarized = self.pipelines;
            lines.push(self.summary());
        }
        lines
    }

    pub(crate) fn summary(&self) -> String {
        format!(
            "cs2metal: pipelines so far: {} created, {} times over {} ms ({:.1} s in all), the longest {} ms",
            self.pipelines,
            self.slow,
            SLOW.as_millis(),
            self.slow_time.as_secs_f64(),
            self.longest.as_millis()
        )
    }
}

/// Counts a creation the Vulkan bridge timed, and writes what it says.
pub(crate) fn created(count: u32, took: std::time::Duration) {
    static CREATIONS: std::sync::Mutex<Creations> = std::sync::Mutex::new(Creations {
        pipelines: 0,
        slow: 0,
        slow_time: std::time::Duration::ZERO,
        longest: std::time::Duration::ZERO,
        last_summary: None,
        summarized: 0,
    });
    let clock = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis());
    let lines = match CREATIONS.lock() {
        Ok(mut creations) => creations.add(count, took, std::time::Instant::now(), clock),
        Err(_) => return,
    };
    for line in lines {
        if line.starts_with("cs2metal: pipelines so far") && crate::async_pipelines::enabled() {
            let (deferred, skipped, waited) = crate::async_pipelines::counts();
            eprintln!(
                "{line}; {deferred} left to compile in the background, {skipped} draws left out meanwhile, {waited} destructions waited for a worker"
            );
        } else {
            eprintln!("{line}");
        }
    }
}

/// A pipeline a worker made after the game stopped waiting for it.
pub(crate) fn compiled_late(took: std::time::Duration) {
    static NAMED: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
    if NAMED.fetch_add(1, std::sync::atomic::Ordering::Relaxed) < 20 {
        eprintln!(
            "cs2metal: pipelines: one made in the background in {} ms; its draws were left out meanwhile",
            took.as_millis()
        );
    }
}

/// How the record's lock is taken.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Lock {
    /// By each session that records; sessions do not exclude each other.
    Shared,
    /// By a merge or a replay, which no session may run beside.
    Exclusive,
}

/// The lock file in a record's directory.
pub const LOCK_FILE: &str = ".lock";

/// Takes the record's lock without waiting: the open lock file, held until it
/// is closed, or `None` when the other kind is held.
pub fn lock(dir: &Path, how: Lock) -> std::io::Result<Option<std::fs::File>> {
    use std::os::fd::AsRawFd;
    let file = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(dir.join(LOCK_FILE))?;
    let operation = match how {
        Lock::Shared => libc::LOCK_SH,
        Lock::Exclusive => libc::LOCK_EX,
    } | libc::LOCK_NB;
    // SAFETY: flock on a descriptor this function owns.
    if unsafe { libc::flock(file.as_raw_fd(), operation) } == 0 {
        return Ok(Some(file));
    }
    let error = std::io::Error::last_os_error();
    if error.raw_os_error() == Some(libc::EWOULDBLOCK) {
        Ok(None)
    } else {
        Err(error)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A directory of its own for each test, removed when dropped.
    struct Dir(std::path::PathBuf);
    impl Dir {
        fn new(name: &str, manifest: bool) -> Dir {
            let dir = std::env::temp_dir()
                .join(format!("cs2metal-pipelines-{name}-{}", std::process::id()));
            std::fs::create_dir_all(&dir).expect("mkdir");
            if manifest {
                std::fs::write(dir.join("VkLayer_fossilize.json"), "{}").expect("write");
            }
            Dir(dir)
        }
        fn path(&self) -> &Path {
            &self.0
        }
    }
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn sessions_share_the_lock_and_a_merge_excludes_them() {
        let dir = Dir::new("lock", false);
        let one = lock(dir.path(), Lock::Shared).expect("lock").expect("held");
        let two = lock(dir.path(), Lock::Shared).expect("lock").expect("held");
        assert!(lock(dir.path(), Lock::Exclusive).expect("lock").is_none());
        drop((one, two));
        let merge = lock(dir.path(), Lock::Exclusive)
            .expect("lock")
            .expect("held");
        assert!(lock(dir.path(), Lock::Shared).expect("lock").is_none());
        drop(merge);
        assert!(lock(dir.path(), Lock::Shared).expect("lock").is_some());
    }

    #[test]
    fn slow_creations_are_named_and_summarized() {
        use std::time::{Duration, Instant};
        let start = Instant::now();
        let mut c = Creations::default();
        let lines = c.add(1, Duration::from_millis(2), start, 1_000_123);
        assert_eq!(lines.len(), 1, "the first summary: {lines:?}");
        assert!(
            lines[0].contains("1 created, 0 times over 50 ms"),
            "{lines:?}"
        );
        let lines = c.add(
            3,
            Duration::from_millis(412),
            start + Duration::from_secs(1),
            1_001_456,
        );
        assert_eq!(
            lines,
            [
                "cs2metal: pipelines: 3 created in 412 ms at 1001.456 (Unix time), compiled for Metal"
            ]
        );
        let lines = c.add(
            1,
            Duration::from_millis(5),
            start + Duration::from_secs(61),
            0,
        );
        assert_eq!(
            lines,
            [
                "cs2metal: pipelines so far: 5 created, 1 times over 50 ms (0.4 s in all), the longest 412 ms"
            ]
        );
        // Nothing new: no summary.
        assert!(
            c.add(0, Duration::ZERO, start + Duration::from_secs(200), 0)
                .is_empty()
        );
    }

    #[test]
    fn only_the_first_slow_creations_are_named() {
        use std::time::{Duration, Instant};
        let now = Instant::now();
        let mut c = Creations::default();
        let named = (0..NAMED + 10)
            .flat_map(|_| c.add(1, Duration::from_millis(80), now, 0))
            .filter(|l| l.contains("compiled for Metal"))
            .count();
        assert_eq!(named, NAMED as usize);
        assert_eq!(c.slow, NAMED + 10);
    }

    #[test]
    fn conversions_are_kept_in_the_record_directory() {
        assert_eq!(
            conversions_dir(Some("/data/pipelines"), false),
            Some(PathBuf::from("/data/pipelines/conversions"))
        );
    }

    #[test]
    fn conversions_follow_what_the_environment_already_says() {
        // A directory of the owner's choosing, or none at all when it is empty.
        assert_eq!(conversions_dir(Some("/data/pipelines"), true), None);
    }

    #[test]
    fn no_conversions_without_a_record_directory_the_driver_takes() {
        assert_eq!(conversions_dir(None, false), None);
        assert_eq!(conversions_dir(Some(""), false), None);
        assert_eq!(conversions_dir(Some("relative/pipelines"), false), None);
    }

    #[test]
    fn nothing_is_set_without_the_variables() {
        assert_eq!(recording_environment(None, None, |_| None), Ok(Vec::new()));
    }

    #[test]
    fn one_variable_alone_is_refused() {
        assert!(recording_environment(Some("/l"), None, |_| None).is_err());
        assert!(recording_environment(None, Some("/c"), |_| None).is_err());
        assert!(recording_environment(Some(""), Some("/c"), |_| None).is_err());
    }

    #[test]
    fn a_layer_directory_without_the_manifest_is_refused() {
        let empty = Dir::new("empty", false);
        let err = recording_environment(empty.path().to_str(), Some("/c"), |_| None);
        assert!(err.expect_err("refused").contains("VkLayer_fossilize.json"));
    }

    #[test]
    fn the_layer_is_found_enabled_and_told_where_to_write() {
        let layer = Dir::new("found", true);
        let l = layer.path().to_str().expect("path");
        let vars = recording_environment(Some(l), Some("/db"), |_| None).expect("vars");
        assert_eq!(
            vars,
            vec![
                ("VK_ADD_LAYER_PATH", l.to_string()),
                ("VK_LOADER_LAYERS_ENABLE", LAYER.to_string()),
                ("FOSSILIZE_DUMP_PATH", "/db/cs2".to_string()),
            ]
        );
    }

    #[test]
    fn variables_already_set_are_kept() {
        let layer = Dir::new("kept", true);
        let l = layer.path().to_str().expect("path");
        let vars = recording_environment(Some(l), Some("/db"), |name| match name {
            "VK_ADD_LAYER_PATH" => Some("/other".to_string()),
            "VK_LOADER_LAYERS_ENABLE" => Some(format!("VK_LAYER_x,{LAYER}")),
            _ => None,
        })
        .expect("vars");
        assert_eq!(vars[0].1, format!("{l}:/other"));
        assert_eq!(vars[1].1, format!("VK_LAYER_x,{LAYER}"));
    }
}
