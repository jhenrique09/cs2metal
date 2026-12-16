//! `cs2metal`: command-line front end. Every command here is read-only with
//! respect to the game installation.

use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::time::{Duration, Instant};

use clap::{Parser, Subcommand};

mod shaders;
use cs2metal_elf::{Elf, consts};
use cs2metal_integrity::{Baseline, Mode};

/// Where baselines go by default: an ignored directory of the checkout.
const DEFAULT_BASELINE: &str = "baselines/cs2-linux.json";

/// Exit status of `baseline verify` when the installation differs from its baseline,
/// and of `tls scan` when a module's rewrite is not clean.
const EXIT_MISMATCH: u8 = 4;

#[derive(Debug, Parser)]
#[command(
    name = "cs2metal",
    version,
    about = "Run the CS2 Linux build on Apple silicon"
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Debug, Subcommand)]
enum Command {
    /// Describe one ELF object: identity, segments, dependencies, imports, relocations.
    Inspect {
        file: PathBuf,
        /// Print the full parse as JSON instead of a summary.
        #[arg(long)]
        json: bool,
    },
    /// Scan an installation and list what the host must provide.
    Inventory {
        game_dir: PathBuf,
        /// Write the full inventory as JSON to this file.
        #[arg(long)]
        json: Option<PathBuf>,
        /// Write the Markdown report to this file instead of standard output.
        #[arg(long)]
        markdown: Option<PathBuf>,
    },
    /// Record or verify the integrity baseline of an installation.
    Baseline {
        #[command(subcommand)]
        action: BaselineAction,
    },
    /// Thread-local storage analysis of guest code.
    Tls {
        #[command(subcommand)]
        action: TlsAction,
    },
    /// Start CS2's Linux build, verified against its baseline first, under the
    /// rebuilt glibc, as the game's own cs2.sh would on Linux. Only in an x86-64
    /// build of cs2metal. Arguments after `--` go to the engine.
    Run {
        /// The installation (the directory that holds `game/`).
        #[arg(long)]
        game_dir: PathBuf,
        /// The Steam Linux Runtime 3 `files` directory (from roadmap step A5).
        #[arg(long)]
        runtime_dir: PathBuf,
        /// The rebuilt glibc (target/guest-glibc).
        #[arg(long, default_value = "target/guest-glibc")]
        glibc: PathBuf,
        #[arg(long, default_value = DEFAULT_BASELINE)]
        baseline: PathBuf,
        /// Where the game's writes into its installation go instead; by default
        /// a sibling directory named after it with `.overlay`.
        #[arg(long)]
        overlay_dir: Option<PathBuf>,
        /// The shims `cs2metal shims` wrote; by default `shims/` in the glibc's
        /// directory.
        #[arg(long)]
        shims_dir: Option<PathBuf>,
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// Write the guest's shim libraries for the game's SDL, the Vulkan loader, and
    /// the Steam client library, from the functions the game's SDL and the macOS
    /// Steam client library export. No compiler is needed; run it again after an
    /// update of the game or of Steam.
    Shims {
        /// The installation (the directory that holds `game/`).
        #[arg(long)]
        game_dir: PathBuf,
        /// The macOS Steam client library; by default the one the Steam bridge
        /// loads (`CS2METAL_STEAMCLIENT`, else Steam for macOS's own).
        #[arg(long)]
        steamclient: Option<PathBuf>,
        /// Where the shims go, made if missing.
        #[arg(long)]
        out: PathBuf,
    },
    /// Run a Linux program under the rebuilt glibc of tools/guest-glibc.sh, with its
    /// system calls answered by the host. Only in an x86-64 build of cs2metal.
    Exec {
        /// The directory of the rebuilt glibc (target/guest-glibc).
        #[arg(long)]
        glibc: PathBuf,
        /// More directories for ld.so to search, after the glibc's and before the
        /// program's own.
        #[arg(long)]
        library_path: Vec<PathBuf>,
        /// The guest's environment, NAME=value; nothing is inherited.
        #[arg(long = "env")]
        env: Vec<String>,
        program: PathBuf,
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// The Vulkan names the renderer module carries, and what each driver offers.
    Vulkan {
        #[command(subcommand)]
        action: VulkanAction,
    },
    /// The record of the game's pipelines, and its replay into Metal's shader
    /// cache before a match. Runs from inside the host's bundle.
    Shaders {
        #[command(subcommand)]
        action: shaders::ShadersAction,
    },
}

#[derive(Debug, Subcommand)]
enum VulkanAction {
    /// List the Vulkan extension and command names in the renderer module. `path` is
    /// the module, or an installation, where the Linux renderer module is used.
    Scan {
        path: PathBuf,
        /// Write the names as JSON to this file.
        #[arg(long)]
        json: Option<PathBuf>,
    },
    /// Cross the renderer's names with `vulkaninfo --json` reports, one per driver.
    /// Each report is labelled by its file name without a `vulkaninfo-` prefix.
    Compare {
        path: PathBuf,
        #[arg(required = true)]
        reports: Vec<PathBuf>,
        /// Write the Markdown report to this file instead of standard output.
        #[arg(long)]
        markdown: Option<PathBuf>,
    },
}

/// The renderer module inside an installation.
const RENDERER_MODULE: &str = "game/bin/linuxsteamrt64/librendersystemvulkan.so";

fn renderer_names(path: &Path) -> Result<(PathBuf, cs2metal_vulkan::Names), String> {
    let module = if path.is_dir() {
        path.join(RENDERER_MODULE)
    } else {
        path.to_owned()
    };
    let bytes = fs::read(&module).map_err(|e| format!("{}: {e}", module.display()))?;
    Ok((module, cs2metal_vulkan::scan_names(&bytes)))
}

fn vulkan(action: VulkanAction) -> Result<ExitCode, String> {
    match action {
        VulkanAction::Scan { path, json } => {
            let (_, names) = renderer_names(&path)?;
            if let Some(out) = json {
                let text = serde_json::to_string_pretty(&names).map_err(|e| e.to_string())?;
                write_report(&out, &text)?;
            }
            for e in &names.extensions {
                println!("{e}");
            }
            eprintln!(
                "cs2metal: {} extension names, {} command names",
                names.extensions.len(),
                names.commands.len()
            );
        }
        VulkanAction::Compare {
            path,
            reports,
            markdown,
        } => {
            let (module, names) = renderer_names(&path)?;
            let mut drivers = Vec::new();
            for report in &reports {
                let text =
                    fs::read_to_string(report).map_err(|e| format!("{}: {e}", report.display()))?;
                let stem = report
                    .file_stem()
                    .map_or_else(String::new, |s| s.to_string_lossy().into_owned());
                let label = stem.strip_prefix("vulkaninfo-").unwrap_or(&stem);
                let driver = cs2metal_vulkan::DriverReport::from_vulkaninfo(label, &text)
                    .map_err(|e| format!("{}: {e}", report.display()))?;
                drivers.push(driver);
            }
            let name = module
                .file_name()
                .map_or_else(String::new, |n| n.to_string_lossy().into_owned());
            let report = cs2metal_vulkan::markdown(&name, &names, &drivers);
            match markdown {
                Some(out) => write_report(&out, &report)?,
                None => print!("{report}"),
            }
        }
    }
    Ok(ExitCode::SUCCESS)
}

#[derive(Debug, Subcommand)]
enum TlsAction {
    /// Scan an ELF file, or every ELF file under a directory, for fs accesses, unwind
    /// coverage, and TLS models. Exits with status 4 when any module's rewrite is
    /// not clean.
    Scan {
        path: PathBuf,
        /// Write the full scan as JSON to this file.
        #[arg(long)]
        json: Option<PathBuf>,
        /// Write the Markdown report to this file instead of standard output.
        #[arg(long)]
        markdown: Option<PathBuf>,
    },
}

#[derive(Debug, Subcommand)]
enum BaselineAction {
    /// Hash every file of the installation. Run it right after steamcmd's `validate`.
    Record {
        game_dir: PathBuf,
        /// Where to write the baseline.
        #[arg(long, default_value = DEFAULT_BASELINE)]
        output: PathBuf,
        /// Replace an existing baseline.
        #[arg(long)]
        force: bool,
    },
    /// Compare the installation with its baseline. Exits with status 4 on any difference.
    Verify {
        game_dir: PathBuf,
        #[arg(long, default_value = DEFAULT_BASELINE)]
        baseline: PathBuf,
        /// Hash again only files whose size or modification time changed.
        #[arg(long)]
        quick: bool,
    },
}

fn main() -> ExitCode {
    // A host that LaunchServices starts has nowhere to write: CS2METAL_LOG names
    // a file for its output.
    if let Some(path) = std::env::var_os("CS2METAL_LOG") {
        let path = PathBuf::from(path);
        if let Err(e) = cs2metal_linux::redirect_output(&path) {
            eprintln!("cs2metal: {}: {e}", path.display());
        }
    }
    match run(Cli::parse()) {
        Ok(code) => code,
        Err(message) => {
            eprintln!("cs2metal: {message}");
            ExitCode::FAILURE
        }
    }
}

fn run(cli: Cli) -> Result<ExitCode, String> {
    match cli.command {
        Command::Inspect { file, json } => {
            let bytes = fs::read(&file).map_err(|e| format!("{}: {e}", file.display()))?;
            let elf =
                cs2metal_elf::parse(&bytes).map_err(|e| format!("{}: {e}", file.display()))?;
            if json {
                let text = serde_json::to_string_pretty(&elf).map_err(|e| e.to_string())?;
                println!("{text}");
            } else {
                print!("{}", summary(&elf));
            }
            Ok(ExitCode::SUCCESS)
        }
        Command::Inventory {
            game_dir,
            json,
            markdown,
        } => {
            let inventory = cs2metal_inventory::scan(&game_dir).map_err(|e| e.to_string())?;
            if let Some(path) = json {
                let text = serde_json::to_string_pretty(&inventory).map_err(|e| e.to_string())?;
                write_report(&path, &text)?;
            }
            let report = cs2metal_inventory::markdown(&inventory);
            match markdown {
                Some(path) => write_report(&path, &report)?,
                None => print!("{report}"),
            }
            eprintln!(
                "cs2metal: {} modules, {} host libraries, {} host symbols",
                inventory.modules.len(),
                inventory.host_libraries.len(),
                inventory.required_symbol_count()
            );
            Ok(ExitCode::SUCCESS)
        }
        Command::Baseline { action } => baseline(action),
        Command::Vulkan { action } => vulkan(action),
        Command::Shaders { action } => shaders::run(action),
        Command::Run {
            game_dir,
            runtime_dir,
            glibc,
            baseline,
            overlay_dir,
            shims_dir,
            args,
        } => run_game(
            &game_dir,
            &runtime_dir,
            &glibc,
            &baseline,
            Dirs {
                overlay: overlay_dir,
                shims: shims_dir,
            },
            args,
        ),
        Command::Shims {
            game_dir,
            steamclient,
            out,
        } => shims(&game_dir, steamclient, &out),
        Command::Exec {
            glibc,
            library_path,
            env,
            program,
            args,
        } => {
            let absolute =
                |p: &Path| std::path::absolute(p).map_err(|e| format!("{}: {e}", p.display()));
            let glibc = absolute(&glibc)?;
            let program = absolute(&program)?;
            let mut dirs = vec![glibc.clone()];
            for d in &library_path {
                dirs.push(absolute(d)?);
            }
            if let Some(parent) = program.parent() {
                dirs.push(parent.to_owned());
            }
            let launch = cs2metal_linux::Launch {
                ld_so: glibc.join("ld-linux-x86-64.so.2"),
                library_path: dirs,
                program,
                args,
                env,
                overlay: None,
                shims: None,
            };
            match cs2metal_linux::exec(&launch) {
                Ok(never) => match never {},
                Err(e) => Err(e.to_string()),
            }
        }
        Command::Tls {
            action:
                TlsAction::Scan {
                    path,
                    json,
                    markdown,
                },
        } => {
            let entries = cs2metal_codescan::scan_path(&path)
                .map_err(|e| format!("{}: {e}", path.display()))?;
            if let Some(out) = json {
                let text = serde_json::to_string_pretty(&entries).map_err(|e| e.to_string())?;
                write_report(&out, &text)?;
            }
            let report = cs2metal_codescan::markdown(&entries);
            match markdown {
                Some(out) => write_report(&out, &report)?,
                None => print!("{report}"),
            }
            let scanned: Vec<_> = entries
                .iter()
                .filter_map(|e| e.result.as_ref().ok())
                .collect();
            let clean = scanned.iter().filter(|m| m.rewrite_is_clean()).count();
            eprintln!(
                "cs2metal: {} modules scanned, {} clean, {} failed to parse",
                scanned.len(),
                clean,
                entries.len() - scanned.len()
            );
            Ok(
                if clean == scanned.len() && scanned.len() == entries.len() {
                    ExitCode::SUCCESS
                } else {
                    ExitCode::from(EXIT_MISMATCH)
                },
            )
        }
    }
}

/// Verifies the installation against its baseline, quickly; prints differences.
fn verify_installation(game_dir: &Path, baseline: &Path) -> Result<bool, String> {
    let text = fs::read_to_string(baseline).map_err(|e| format!("{}: {e}", baseline.display()))?;
    let recorded = Baseline::from_json(&text).map_err(|e| e.to_string())?;
    let report = with_progress(|p| cs2metal_integrity::verify(game_dir, &recorded, Mode::Quick, p))
        .map_err(|e| e.to_string())?;
    for difference in report.differences.iter().take(20) {
        println!("{difference}");
    }
    eprintln!(
        "cs2metal: {} files checked, {} differences",
        report.files_checked,
        report.differences.len()
    );
    Ok(report.is_clean())
}

/// `cs2metal run`: the installation verified, then the engine started as cs2.sh
/// would start it on Linux: from `game/`, with `bin/linuxsteamrt64` on the library
/// path, on the Steam Linux Runtime's libraries.
/// Where `run` puts what is not in the installation.
struct Dirs {
    overlay: Option<PathBuf>,
    shims: Option<PathBuf>,
}

/// Where the runtime keeps libthai's dictionary, `thbrk.tri`.
fn thai_dictionary_dir(runtime: &Path) -> PathBuf {
    runtime.join("share/libthai")
}

/// The game's whole environment; nothing is inherited from the host's.
///
/// `LIBTHAI_DICTDIR`: libthai looks for its dictionary in `/usr/share/libthai`,
/// which macOS does not have. Without it `th_brk_new` returns null, and the
/// game's Pango hands that null to `th_brk_delete`, which reads through it: the
/// first Thai text on screen, a player's name for one, ended the game.
fn game_environment(home: &str, user: &str, bin: &Path, runtime: &Path) -> Vec<String> {
    vec![
        format!("HOME={home}"),
        format!("USER={user}"),
        "PATH=/usr/bin:/bin".to_owned(),
        "LANG=C.UTF-8".to_owned(),
        format!("LD_LIBRARY_PATH={}", bin.display()),
        format!("LIBTHAI_DICTDIR={}", thai_dictionary_dir(runtime).display()),
    ]
}

fn run_game(
    game_dir: &Path,
    runtime_dir: &Path,
    glibc: &Path,
    baseline: &Path,
    dirs: Dirs,
    args: Vec<String>,
) -> Result<ExitCode, String> {
    if !verify_installation(game_dir, baseline)? {
        eprintln!("cs2metal: the installation differs from its baseline; not starting");
        return Ok(ExitCode::from(EXIT_MISMATCH));
    }
    let absolute = |p: &Path| std::path::absolute(p).map_err(|e| format!("{}: {e}", p.display()));
    let game = absolute(&game_dir.join("game"))?;
    let bin = game.join("bin/linuxsteamrt64");
    let glibc = absolute(glibc)?;
    let runtime = absolute(runtime_dir)?;
    let library_path = vec![
        glibc.clone(),
        bin.clone(),
        runtime.join("lib/x86_64-linux-gnu"),
        runtime.join("usr/lib/x86_64-linux-gnu"),
    ];
    let home = std::env::var("HOME").unwrap_or_default();
    let user = std::env::var("USER").unwrap_or_default();
    let env = game_environment(&home, &user, &bin, &runtime);
    let dictionary = thai_dictionary_dir(&runtime).join("thbrk.tri");
    if !dictionary.is_file() {
        eprintln!(
            "cs2metal: {} is missing; the game will stop at the first Thai text it shows. \
             Run ./install.sh, or repair the game in the app",
            dictionary.display()
        );
    }
    let installation = absolute(game_dir)?;
    let shims = dirs.shims.as_deref().map(absolute).transpose()?;
    let upper = match dirs.overlay {
        Some(d) => absolute(&d)?,
        None => {
            let mut name = installation.file_name().unwrap_or_default().to_owned();
            name.push(".overlay");
            installation.with_file_name(name)
        }
    };
    std::fs::create_dir_all(&upper).map_err(|e| format!("{}: {e}", upper.display()))?;
    eprintln!("cs2metal: the game's writes go to {}", upper.display());
    std::env::set_current_dir(&game).map_err(|e| format!("{}: {e}", game.display()))?;
    let launch = cs2metal_linux::Launch {
        ld_so: glibc.join("ld-linux-x86-64.so.2"),
        library_path,
        program: bin.join("cs2"),
        args,
        env,
        overlay: Some(cs2metal_linux::Overlay {
            installation,
            upper,
        }),
        shims,
    };
    eprintln!("cs2metal: starting {}", launch.program.display());
    match cs2metal_linux::exec(&launch) {
        Ok(never) => match never {},
        Err(e) => Err(e.to_string()),
    }
}

/// `cs2metal shims`: the three shims, each written beside its place and renamed
/// over it, so that a running game keeps the one it loaded.
fn shims(game_dir: &Path, steamclient: Option<PathBuf>, out: &Path) -> Result<ExitCode, String> {
    use cs2metal_shimgen::Kind;
    let read = |p: &Path| fs::read(p).map_err(|e| format!("{}: {e}", p.display()));
    let sdl = game_dir.join("game/bin/linuxsteamrt64/libSDL3.so.0");
    let sdl_names =
        cs2metal_shimgen::sdl_names(&read(&sdl)?).map_err(|e| format!("{}: {e}", sdl.display()))?;
    let client =
        steamclient.unwrap_or_else(|| PathBuf::from(cs2metal_linux::steam_client_library()));
    let steam_names = cs2metal_shimgen::steam_names(&read(&client)?)
        .map_err(|e| format!("{}: {e}", client.display()))?;
    let vulkan_names: Vec<String> = cs2metal_shimgen::VULKAN_NAMES
        .iter()
        .map(|n| (*n).to_owned())
        .collect();
    fs::create_dir_all(out).map_err(|e| format!("{}: {e}", out.display()))?;
    for (kind, names) in [
        (Kind::Steam, &steam_names),
        (Kind::Sdl, &sdl_names),
        (Kind::Vulkan, &vulkan_names),
    ] {
        let bytes =
            cs2metal_shimgen::write(kind, names).map_err(|e| format!("{}: {e}", kind.soname()))?;
        let path = out.join(kind.soname());
        let new = out.join(format!("{}.new", kind.soname()));
        fs::write(&new, bytes).map_err(|e| format!("{}: {e}", new.display()))?;
        fs::rename(&new, &path).map_err(|e| format!("{}: {e}", path.display()))?;
        eprintln!(
            "cs2metal: {} with {} functions",
            path.display(),
            names.len()
        );
    }
    Ok(ExitCode::SUCCESS)
}

fn gigabytes(bytes: u64) -> f64 {
    bytes as f64 / 1e9
}

/// Runs `work` while a second thread reports the bytes hashed every few seconds.
fn with_progress<T>(work: impl FnOnce(&AtomicU64) -> T) -> T {
    let progress = AtomicU64::new(0);
    let done = AtomicBool::new(false);
    let start = Instant::now();
    std::thread::scope(|scope| {
        scope.spawn(|| {
            let mut last = Instant::now();
            while !done.load(Ordering::Relaxed) {
                std::thread::sleep(Duration::from_millis(100));
                if last.elapsed() >= Duration::from_secs(5) {
                    last = Instant::now();
                    eprintln!(
                        "cs2metal: {:.1} GB hashed ({:.0} s)",
                        gigabytes(progress.load(Ordering::Relaxed)),
                        start.elapsed().as_secs_f64()
                    );
                }
            }
        });
        let result = work(&progress);
        done.store(true, Ordering::Relaxed);
        result
    })
}

fn baseline(action: BaselineAction) -> Result<ExitCode, String> {
    match action {
        BaselineAction::Record {
            game_dir,
            output,
            force,
        } => {
            if output.exists() && !force {
                return Err(format!(
                    "{} exists; pass --force to replace it",
                    output.display()
                ));
            }
            let start = Instant::now();
            let baseline = with_progress(|p| cs2metal_integrity::record(&game_dir, p))
                .map_err(|e| e.to_string())?;
            write_report(&output, &baseline.to_json())?;
            eprintln!(
                "cs2metal: recorded {} files and {} links, {:.1} GB, in {:.0} s, to {}",
                baseline.files.len(),
                baseline.links.len(),
                gigabytes(baseline.total_bytes()),
                start.elapsed().as_secs_f64(),
                output.display()
            );
            Ok(ExitCode::SUCCESS)
        }
        BaselineAction::Verify {
            game_dir,
            baseline,
            quick,
        } => {
            let text = fs::read_to_string(&baseline)
                .map_err(|e| format!("{}: {e}", baseline.display()))?;
            let recorded = Baseline::from_json(&text).map_err(|e| e.to_string())?;
            let mode = if quick { Mode::Quick } else { Mode::Full };
            let report =
                with_progress(|p| cs2metal_integrity::verify(&game_dir, &recorded, mode, p))
                    .map_err(|e| e.to_string())?;
            const SHOWN: usize = 20;
            for difference in report.differences.iter().take(SHOWN) {
                println!("{difference}");
            }
            if report.differences.len() > SHOWN {
                println!("... and {} more", report.differences.len() - SHOWN);
            }
            eprintln!(
                "cs2metal: {} files checked, {} hashed ({:.1} GB), {} differences",
                report.files_checked,
                report.files_hashed,
                gigabytes(report.bytes_hashed),
                report.differences.len()
            );
            Ok(if report.is_clean() {
                ExitCode::SUCCESS
            } else {
                ExitCode::from(EXIT_MISMATCH)
            })
        }
    }
}

fn write_report(path: &Path, text: &str) -> Result<(), String> {
    if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
        fs::create_dir_all(parent).map_err(|e| format!("{}: {e}", parent.display()))?;
    }
    fs::write(path, text).map_err(|e| format!("{}: {e}", path.display()))
}

fn summary(elf: &Elf) -> String {
    let mut out = String::new();
    let w = &mut out;
    let _ = writeln!(
        w,
        "type:        {:?}{}",
        elf.object_type,
        if elf.is_pie() { " (PIE)" } else { "" }
    );
    let _ = writeln!(w, "machine:     {}", elf.machine_name());
    let _ = writeln!(w, "entry:       {:#x}", elf.entry);
    if let Some((lo, hi)) = elf.load_span() {
        let _ = writeln!(w, "load span:   {lo:#x}..{hi:#x}");
    }
    if let Some(interp) = &elf.interpreter {
        let _ = writeln!(w, "interpreter: {interp}");
    }
    if let Some(soname) = &elf.soname {
        let _ = writeln!(w, "soname:      {soname}");
    }
    for path in elf.rpath.iter().chain(&elf.runpath) {
        let _ = writeln!(w, "search path: {path}");
    }
    if let Some(tls) = &elf.tls {
        let _ = writeln!(
            w,
            "tls:         {} bytes initialized, {} per thread, align {}",
            tls.file_size, tls.memory_size, tls.align
        );
    }
    let _ = writeln!(
        w,
        "flags:       bind_now={} static_tls={} textrel={}",
        elf.flags.bind_now, elf.flags.static_tls, elf.flags.text_relocations
    );

    let _ = writeln!(w, "\nsegments:");
    for s in &elf.segments {
        let _ = writeln!(
            w,
            "  {:<13} {} vaddr {:#012x} file {:#x} mem {:#x}",
            s.name(),
            s.permissions(),
            s.vaddr,
            s.file_size,
            s.memory_size
        );
    }

    let _ = writeln!(w, "\nneeded:");
    for n in &elf.needed {
        let _ = writeln!(w, "  {n}");
    }

    let mut by_library: BTreeMap<&str, usize> = BTreeMap::new();
    for import in elf.imports() {
        let library = import
            .version
            .as_ref()
            .and_then(|v| v.library.as_deref())
            .unwrap_or("(unversioned)");
        *by_library.entry(library).or_default() += 1;
    }
    let _ = writeln!(
        w,
        "\nimports: {} ({} exports)",
        elf.imports().count(),
        elf.exports().count()
    );
    for (library, count) in by_library {
        let _ = writeln!(w, "  {library:<24} {count}");
    }

    let _ = writeln!(w, "\nrelocations: {}", elf.relocations.total());
    for (&kind, &count) in &elf.relocations.counts {
        let name = consts::x86_64_relocation_name(kind).unwrap_or("unknown");
        let _ = writeln!(w, "  {name:<24} {count}");
    }
    if elf.relocations.relr_words > 0 {
        let _ = writeln!(w, "  {:<24} {}", "RELR words", elf.relocations.relr_words);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_game_is_told_where_the_thai_dictionary_is() {
        let env = game_environment(
            "/h",
            "u",
            Path::new("/game/bin"),
            Path::new("/runtime/files"),
        );
        assert!(env.contains(&"LIBTHAI_DICTDIR=/runtime/files/share/libthai".to_owned()));
        assert!(env.contains(&"LD_LIBRARY_PATH=/game/bin".to_owned()));
    }
}
