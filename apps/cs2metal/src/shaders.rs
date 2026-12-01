//! `cs2metal shaders`: the record of the game's pipelines and its replay into
//! Metal's shader cache (docs/SHADER_CACHE_DECISION.md).
//!
//! The replay must run from inside the host's bundle, beside the host: Metal
//! files what it compiles under the bundle's identifier, and the game reads
//! only its own bundle's cache. The tools are found beside this program.

use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

use clap::Subcommand;
use cs2metal_shadercache::{self as cache, Driver, Need, Record, Stamp, Tools};

/// Exit status when a session holds the record.
const EXIT_BUSY: u8 = 3;

#[derive(Debug, Subcommand)]
pub enum ShadersAction {
    /// Says whether the record must be replayed, as one line of JSON:
    /// {"state": "empty" | "ready" | "replay", "reason": ..., "parts": n}.
    Status {
        /// The record's directory.
        #[arg(long)]
        record: PathBuf,
    },
    /// Merges the parts sessions wrote into the record.
    Merge {
        #[arg(long)]
        record: PathBuf,
    },
    /// Merges, then replays the record when Metal's cache cannot be trusted,
    /// or always with --force. Writes "progress <done> <total>" lines on
    /// standard output while it replays. The driver is the one
    /// VK_DRIVER_FILES names, as for the game.
    Prepare {
        #[arg(long)]
        record: PathBuf,
        /// Replays even if the stamp says Metal's cache is ready.
        #[arg(long)]
        force: bool,
        /// Replay threads; by default one per core.
        #[arg(long)]
        threads: Option<usize>,
        /// The macOS Vulkan loader; by default CS2METAL_VULKAN_LOADER.
        #[arg(long)]
        loader: Option<PathBuf>,
    },
}

pub fn run(action: ShadersAction) -> Result<ExitCode, String> {
    match action {
        ShadersAction::Status { record } => status(&Record::new(record)),
        ShadersAction::Merge { record } => {
            let record = Record::new(record);
            let Some(_lock) = exclusive(&record)? else {
                return Ok(busy());
            };
            let merged = cache::merge(&record, &tools()?).map_err(|e| e.to_string())?;
            eprintln!(
                "cs2metal: merged {} part(s) into {} record(s)",
                merged.parts, merged.groups
            );
            Ok(ExitCode::SUCCESS)
        }
        ShadersAction::Prepare {
            record,
            force,
            threads,
            loader,
        } => prepare(&Record::new(record), force, threads, loader),
    }
}

fn busy() -> ExitCode {
    eprintln!("cs2metal: the game is recording into the record; try again once it has ended");
    ExitCode::from(EXIT_BUSY)
}

fn exclusive(record: &Record) -> Result<Option<std::fs::File>, String> {
    std::fs::create_dir_all(&record.dir).map_err(|e| format!("{}: {e}", record.dir.display()))?;
    cs2metal_linux::lock_record(&record.dir, cs2metal_linux::RecordLock::Exclusive)
        .map_err(|e| format!("{}: {e}", record.dir.display()))
}

/// The host's bundle: `<bundle>/Contents/MacOS/<this program>`.
fn own_bundle() -> Result<(PathBuf, PathBuf), String> {
    let exe = std::env::current_exe().map_err(|e| format!("this program's path: {e}"))?;
    let macos = exe
        .parent()
        .ok_or("this program has no directory")?
        .to_path_buf();
    let contents = macos.parent().filter(|c| c.ends_with("Contents"));
    let Some(contents) = contents else {
        return Err(format!(
            "{} is not inside an application bundle; the replay must run from the host's bundle",
            exe.display()
        ));
    };
    Ok((macos.clone(), contents.join("Info.plist")))
}

fn tools() -> Result<Tools, String> {
    let (macos, _) = own_bundle()?;
    let tools = Tools::in_dir(&macos);
    for tool in [&tools.replayer, &tools.merger] {
        if !tool.is_file() {
            return Err(format!(
                "{} is missing: tools/fossilize-build.sh builds it",
                tool.display()
            ));
        }
    }
    Ok(tools)
}

fn command_output(program: &str, args: &[&str]) -> Result<String, String> {
    let output = Command::new(program)
        .args(args)
        .output()
        .map_err(|e| format!("{program}: {e}"))?;
    if !output.status.success() {
        return Err(format!("{program} {} failed", args.join(" ")));
    }
    Ok(String::from_utf8_lossy(&output.stdout).trim().to_string())
}

/// The driver's manifest, the first VK_DRIVER_FILES names.
fn driver_manifest() -> Result<PathBuf, String> {
    let files = std::env::var("VK_DRIVER_FILES")
        .ok()
        .filter(|f| !f.is_empty())
        .ok_or("VK_DRIVER_FILES names no driver; the replay needs the game's driver")?;
    Ok(PathBuf::from(files.split(':').next().unwrap_or(&files)))
}

/// What Metal's cache, the driver, and macOS are now.
fn current_stamp() -> Result<Stamp, String> {
    let (_, info_plist) = own_bundle()?;
    let plist = std::fs::read_to_string(&info_plist)
        .map_err(|e| format!("{}: {e}", info_plist.display()))?;
    let bundle = cache::bundle_identifier(&plist)
        .ok_or_else(|| format!("{}: no bundle identifier", info_plist.display()))?;
    let library = cache::driver_library(&driver_manifest()?).map_err(|e| e.to_string())?;
    let driver = cache::sha256_file(&library).map_err(|e| e.to_string())?;
    let macos = command_output("/usr/sbin/sysctl", &["-n", "kern.osversion"])?;
    let user_cache = command_output("/usr/bin/getconf", &["DARWIN_USER_CACHE_DIR"])?;
    let metal = Path::new(&user_cache).join(&bundle).join("com.apple.metal");
    let (metal_versions, metal_created) = cache::metal_cache_state(&metal);
    Ok(Stamp {
        driver,
        macos,
        bundle,
        metal_versions,
        metal_created,
    })
}

fn status(record: &Record) -> Result<ExitCode, String> {
    let groups = record.groups().map_err(|e| e.to_string())?;
    let parts: usize = groups.iter().map(|g| g.parts.len()).sum();
    let need = cache::need(
        groups.is_empty(),
        record.stamp().as_ref(),
        &current_stamp()?,
    );
    let (state, reason) = match &need {
        Need::Empty => ("empty", String::new()),
        Need::Ready => ("ready", String::new()),
        Need::Replay(reason) => ("replay", reason.clone()),
    };
    println!(
        "{}",
        serde_json::json!({ "state": state, "reason": reason, "parts": parts })
    );
    Ok(ExitCode::SUCCESS)
}

fn prepare(
    record: &Record,
    force: bool,
    threads: Option<usize>,
    loader: Option<PathBuf>,
) -> Result<ExitCode, String> {
    let Some(_lock) = exclusive(record)? else {
        return Ok(busy());
    };
    let tools = tools()?;
    // A part that cannot be merged stays for the next time; the record is
    // still replayed.
    match cache::merge(record, &tools) {
        Ok(merged) if merged.parts > 0 => eprintln!(
            "cs2metal: merged {} part(s) into {} record(s)",
            merged.parts, merged.groups
        ),
        Ok(_) => {}
        Err(e) => eprintln!("cs2metal: the parts were not merged: {e}"),
    }
    let empty = record.is_empty().map_err(|e| e.to_string())?;
    let need = cache::need(empty, record.stamp().as_ref(), &current_stamp()?);
    let reason = match need {
        // Nothing to replay: what sessions record from now on is compiled
        // into Metal's cache as it is now.
        Need::Empty => {
            record
                .write_stamp(&current_stamp()?)
                .map_err(|e| e.to_string())?;
            eprintln!("cs2metal: nothing recorded yet");
            return Ok(ExitCode::SUCCESS);
        }
        Need::Ready if !force => {
            eprintln!("cs2metal: Metal's cache holds the record");
            return Ok(ExitCode::SUCCESS);
        }
        Need::Ready => "asked to".to_string(),
        Need::Replay(reason) => reason,
    };
    let loader = loader
        .or_else(|| std::env::var_os("CS2METAL_VULKAN_LOADER").map(PathBuf::from))
        .ok_or("no Vulkan loader: pass --loader or set CS2METAL_VULKAN_LOADER")?;
    let driver = Driver {
        manifest: driver_manifest()?,
        loader,
    };
    let threads = threads.unwrap_or_else(|| {
        std::thread::available_parallelism().map_or(4, std::num::NonZeroUsize::get)
    });
    eprintln!("cs2metal: replaying the record ({reason}) on {threads} threads");
    record.forget_stamp().map_err(|e| e.to_string())?;
    let started = std::time::Instant::now();
    let log = record.dir.join(cache::REPLAY_LOG);
    let mut stdout = std::io::stdout();
    let replayed = cache::replay(record, &tools, &driver, threads, &log, |done, total| {
        let _ = writeln!(stdout, "progress {done} {total}");
        let _ = stdout.flush();
    })
    .map_err(|e| format!("{e} (the whole log is {})", log.display()))?;
    record
        .write_stamp(&current_stamp()?)
        .map_err(|e| e.to_string())?;
    eprintln!(
        "cs2metal: replayed {} of {} pipelines in {:.0} s",
        replayed.pipelines,
        replayed.total,
        started.elapsed().as_secs_f64()
    );
    Ok(ExitCode::SUCCESS)
}
