//! Graphics pipelines compiled without holding a frame
//! (docs/ASYNC_PIPELINES_DECISION.md).
//!
//! A pipeline Metal must compile holds the frame that creates it until Metal is
//! done: up to seconds for one, and a first match on a map creates hundreds.
//! Here `vkCreateGraphicsPipelines` copies what the game hands it and creates
//! the pipeline on a worker thread. When the worker is done within [`WAIT`], as
//! it is for every pipeline Metal's cache holds, the game gets the pipeline as
//! before. When it is not, the game gets a stand-in handle at once, and the
//! draws recorded while the stand-in's pipeline is still compiling are left
//! out: the objects they draw appear a few frames late. Once the worker is
//! done, binding the stand-in binds the pipeline.
//!
//! Only graphics pipelines are deferred, and only those whose description this
//! module can copy whole; any other is created as before. Compute pipelines
//! always are: their work feeds later passes, and leaving it out would draw
//! wrong rather than late. So are graphics pipelines that draw without a depth
//! buffer ([`Owned::may_draw_late`]): the game paints a weapon's finish with
//! them, once, and a finish whose painting was left out stayed black. The Rosetta host, whose guest records commands on
//! its own side of the bridge, keeps the old way.

use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex, OnceLock, RwLock, mpsc};
use std::time::Duration;

/// How long the game waits for a worker before it gets a stand-in, while no
/// other pipeline is left to the workers. A pipeline Metal's cache holds takes
/// about a millisecond; one Metal compiles, 50 ms to over a second. While
/// workers are busy the game does not wait at all: a renderer reaching a new
/// part of a map creates pipelines by the hundred, and waiting 20 ms for each
/// held its frames for seconds (1 December 2026).
pub(crate) const WAIT: Duration = Duration::from_millis(20);
/// A frame that never ends: with no present for this long, as while a map
/// loads, the waits counted so far are forgotten ([`Frame`]).
const FRAME_AT_MOST: Duration = Duration::from_millis(100);
/// Workers creating pipelines at once. Two at the utility class, measured
/// beside four at the game's own class on 1 December 2026, held presents as
/// long and took 101 s instead of 73 s to compile a cold match's pipelines,
/// leaving draws out longer.
const WORKERS: usize = 4;

const VK_SUCCESS: i32 = 0;
const BIND_POINT_GRAPHICS: u32 = 0;

/// Whether pipelines are deferred: unless `CS2METAL_ASYNC_PIPELINES=0`, on the
/// native host.
pub(crate) fn enabled() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| {
        std::env::var("CS2METAL_ASYNC_PIPELINES").map_or(true, |v| v != "0")
            && !crate::record::enabled()
    })
}

// --- Copying a description -------------------------------------------------------

/// A copy of a `VkGraphicsPipelineCreateInfo` and everything it points to, in
/// memory of its own, so that a worker can use it after the game's call has
/// returned and the game has reused its own.
pub(crate) struct Owned {
    chunks: Vec<Box<[u64]>>,
    info: u64,
    /// The objects the description names by handle: its shader modules, its
    /// layout, and its render pass. A worker needs them alive until the
    /// pipeline is made ([`hold`]).
    names: Vec<u64>,
}

// SAFETY: the copy is plain memory owned by the value; nothing else refers to it.
unsafe impl Send for Owned {}

impl std::fmt::Debug for Owned {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Owned({} chunks)", self.chunks.len())
    }
}

impl Owned {
    pub(crate) fn info(&self) -> u64 {
        self.info
    }

    /// Whether the pipeline's draws may be left out while it compiles: only if
    /// it draws with a depth or a stencil buffer, as what the game draws anew
    /// each frame does. One without may paint a texture the game keeps, such as
    /// a weapon's finish or a part of the interface: drawn once, so left out
    /// for good (docs/SKIN_FLICKER_MEASUREMENT_2026-12-15.md).
    pub(crate) fn may_draw_late(&self) -> bool {
        // SAFETY: the copy's own memory: the description, and the rendering
        // formats, the only structure `copy` lets its chain hold.
        unsafe {
            let rendering = read::<u64>(self.info, 8);
            rendering != 0 && (read::<u32>(rendering, 32) != 0 || read::<u32>(rendering, 36) != 0)
        }
    }

    /// `len` bytes of fresh memory, eight-byte aligned, zeroed.
    fn alloc(&mut self, len: usize) -> u64 {
        let mut chunk = vec![0u64; len.div_ceil(8).max(1)].into_boxed_slice();
        let at = chunk.as_mut_ptr() as u64;
        self.chunks.push(chunk);
        at
    }

    /// A copy of `len` bytes at `from`, or 0 for a null pointer.
    ///
    /// # Safety
    /// `from` is null or readable for `len` bytes.
    unsafe fn bytes(&mut self, from: u64, len: usize) -> u64 {
        if from == 0 {
            return 0;
        }
        let to = self.alloc(len);
        // SAFETY: the caller's promise for `from`; `to` was just made that long.
        unsafe { std::ptr::copy_nonoverlapping(from as *const u8, to as *mut u8, len) };
        to
    }

    /// A copy of the NUL-terminated string at `from`.
    ///
    /// # Safety
    /// `from` is null or a NUL-terminated string.
    unsafe fn string(&mut self, from: u64) -> u64 {
        if from == 0 {
            return 0;
        }
        // SAFETY: the caller's promise.
        let len = unsafe { std::ffi::CStr::from_ptr(from as *const std::ffi::c_char) }
            .to_bytes_with_nul()
            .len();
        // SAFETY: that many bytes are the string.
        unsafe { self.bytes(from, len) }
    }
}

/// Reads a field of a structure.
///
/// # Safety
/// `at + offset` is readable for a `T`.
unsafe fn read<T: Copy>(at: u64, offset: u64) -> T {
    // SAFETY: the caller's promise.
    unsafe { std::ptr::read_unaligned((at + offset) as *const T) }
}

/// Writes a field of a structure the copy owns.
///
/// # Safety
/// `at + offset` is in a copy's memory and writable for a `T`.
unsafe fn write<T>(at: u64, offset: u64, value: T) {
    // SAFETY: the caller's promise.
    unsafe { std::ptr::write_unaligned((at + offset) as *mut T, value) }
}

/// Vulkan structure types this copier knows.
mod s_type {
    pub const SHADER_STAGE: u32 = 18;
    pub const VERTEX_INPUT: u32 = 19;
    pub const INPUT_ASSEMBLY: u32 = 20;
    pub const TESSELLATION: u32 = 21;
    pub const VIEWPORT: u32 = 22;
    pub const RASTERIZATION: u32 = 23;
    pub const MULTISAMPLE: u32 = 24;
    pub const DEPTH_STENCIL: u32 = 25;
    pub const COLOR_BLEND: u32 = 26;
    pub const DYNAMIC: u32 = 27;
    pub const GRAPHICS_PIPELINE: u32 = 28;
    pub const RENDERING: u32 = 1_000_044_002;
}

/// Copies a sub-structure that points to nothing but an empty chain: its
/// address in the copy, or `None` if it is not of `kind` or chains anything.
///
/// # Safety
/// `from` is null or a structure of at least `size` bytes.
unsafe fn plain(owned: &mut Owned, from: u64, kind: u32, size: usize) -> Option<u64> {
    if from == 0 {
        return Some(0);
    }
    // SAFETY: a Vulkan structure starts with its type and its chain.
    let (ty, next) = unsafe { (read::<u32>(from, 0), read::<u64>(from, 8)) };
    if ty != kind || next != 0 {
        return None;
    }
    // SAFETY: the caller's promise of the size.
    Some(unsafe { owned.bytes(from, size) })
}

/// Copies an array a copied structure points to, and points the copy at it.
///
/// # Safety
/// `at` is a structure in the copy; its pointer at `pointer` is null or an
/// array of `count` elements of `size` bytes.
unsafe fn array(owned: &mut Owned, at: u64, pointer: u64, count: u64, size: usize) {
    // SAFETY: the caller's promises.
    unsafe {
        let from = read::<u64>(at, pointer);
        let to = if count == 0 {
            0
        } else {
            owned.bytes(from, count as usize * size)
        };
        write(at, pointer, to);
    }
}

/// A copy of a `VkGraphicsPipelineCreateInfo` the game hands the driver, or
/// `None` where it holds anything this copier does not know, which is then
/// created as before. The game's pipelines (seen 30 November 2026) chain only
/// a `VkPipelineRenderingCreateInfo`, and set no flags.
///
/// # Safety
/// `info` is a valid `VkGraphicsPipelineCreateInfo`, as the game hands it.
pub(crate) unsafe fn copy(info: u64) -> Option<Owned> {
    let mut owned = Owned {
        chunks: Vec::new(),
        info: 0,
        names: Vec::new(),
    };
    // SAFETY: the caller's promise; every pointer below is one the structure
    // holds, of the type and length Vulkan says, and every write is into the
    // copy just made.
    unsafe {
        if read::<u32>(info, 0) != s_type::GRAPHICS_PIPELINE || read::<u32>(info, 16) != 0 {
            return None;
        }
        let top = owned.bytes(info, 144);
        owned.info = top;

        // The chain: rendering formats only.
        let mut link_at = top + 8;
        let mut next = read::<u64>(info, 8);
        while next != 0 {
            if read::<u32>(next, 0) != s_type::RENDERING {
                return None;
            }
            let copy = owned.bytes(next, 40);
            array(&mut owned, copy, 24, u64::from(read::<u32>(copy, 20)), 4);
            write(link_at, 0, copy);
            link_at = copy + 8;
            next = read::<u64>(next, 8);
        }

        // The stages: an array of structures, each with a name and maybe
        // specialization constants.
        let stage_count = u64::from(read::<u32>(top, 20));
        let stages_from = read::<u64>(top, 24);
        let stages = owned.bytes(stages_from, stage_count as usize * 48);
        write(top, 24, stages);
        for i in 0..stage_count {
            let stage = stages + i * 48;
            if read::<u32>(stage, 0) != s_type::SHADER_STAGE || read::<u64>(stage, 8) != 0 {
                return None;
            }
            let module = read::<u64>(stage, 24);
            if module != 0 {
                owned.names.push(module);
            }
            let name = owned.string(read::<u64>(stage, 32));
            write(stage, 32, name);
            let spec_from = read::<u64>(stage, 40);
            if spec_from != 0 {
                let spec = owned.bytes(spec_from, 32);
                array(&mut owned, spec, 8, u64::from(read::<u32>(spec, 0)), 16);
                let data_size = read::<u64>(spec, 16);
                let data = owned.bytes(read::<u64>(spec, 24), data_size as usize);
                write(spec, 24, data);
                write(stage, 40, spec);
            }
        }

        // The fixed states, each copied whole, with the arrays they point to.
        let vertex = plain(&mut owned, read(top, 32), s_type::VERTEX_INPUT, 48)?;
        if vertex != 0 {
            array(
                &mut owned,
                vertex,
                24,
                u64::from(read::<u32>(vertex, 20)),
                12,
            );
            array(
                &mut owned,
                vertex,
                40,
                u64::from(read::<u32>(vertex, 32)),
                16,
            );
        }
        write(top, 32, vertex);
        let assembly = plain(&mut owned, read(top, 40), s_type::INPUT_ASSEMBLY, 32)?;
        write(top, 40, assembly);
        let tessellation = plain(&mut owned, read(top, 48), s_type::TESSELLATION, 24)?;
        write(top, 48, tessellation);
        let viewport = plain(&mut owned, read(top, 56), s_type::VIEWPORT, 48)?;
        if viewport != 0 {
            array(
                &mut owned,
                viewport,
                24,
                u64::from(read::<u32>(viewport, 20)),
                24,
            );
            array(
                &mut owned,
                viewport,
                40,
                u64::from(read::<u32>(viewport, 32)),
                16,
            );
        }
        write(top, 56, viewport);
        let raster = plain(&mut owned, read(top, 64), s_type::RASTERIZATION, 64)?;
        write(top, 64, raster);
        let multisample = plain(&mut owned, read(top, 72), s_type::MULTISAMPLE, 48)?;
        if multisample != 0 {
            // One 32-bit word of the mask for every 32 samples.
            let samples = u64::from(read::<u32>(multisample, 20));
            array(&mut owned, multisample, 32, samples.div_ceil(32), 4);
        }
        write(top, 72, multisample);
        let depth = plain(&mut owned, read(top, 80), s_type::DEPTH_STENCIL, 104)?;
        write(top, 80, depth);
        let blend = plain(&mut owned, read(top, 88), s_type::COLOR_BLEND, 56)?;
        if blend != 0 {
            array(&mut owned, blend, 32, u64::from(read::<u32>(blend, 28)), 32);
        }
        write(top, 88, blend);
        let dynamic = plain(&mut owned, read(top, 96), s_type::DYNAMIC, 32)?;
        if dynamic != 0 {
            array(
                &mut owned,
                dynamic,
                24,
                u64::from(read::<u32>(dynamic, 20)),
                4,
            );
        }
        write(top, 96, dynamic);
        // A derivative names its base by handle; none is deferred.
        if read::<u64>(top, 128) != 0 {
            return None;
        }
        // The layout and the render pass.
        for offset in [104, 112] {
            let handle = read::<u64>(top, offset);
            if handle != 0 {
                owned.names.push(handle);
            }
        }
    }
    Some(owned)
}

// --- Objects a queued pipeline names --------------------------------------------

/// Vulkan lets the game destroy a pipeline's shader modules, layout, and
/// render pass as soon as `vkCreateGraphicsPipelines` returns. Here it returns
/// before a worker has made the pipeline, so destroying them then would pull
/// them from under the worker: MoltenVK reading a freed layout crashed a
/// worker on 2 December 2026. While a queued pipeline names an object, its
/// destruction waits, and the last worker to let it go destroys it.
#[derive(Debug, Default)]
struct Held {
    /// Queued pipelines that name the object, once per naming.
    by: usize,
    /// The destruction the game asked for meanwhile: the loader's function
    /// and the device.
    destroy: Option<(u64, u64)>,
}

static HELD: Mutex<Option<HashMap<u64, Held>>> = Mutex::new(None);
/// How many objects are held: destructions look only while any is.
static HOLDING: AtomicUsize = AtomicUsize::new(0);

/// Holds the objects a pipeline about to be queued names.
fn hold(names: &[u64]) {
    if names.is_empty() {
        return;
    }
    let Ok(mut held) = HELD.lock() else { return };
    let held = held.get_or_insert_with(HashMap::new);
    for &name in names {
        held.entry(name).or_default().by += 1;
    }
    HOLDING.store(held.len(), Ordering::Release);
}

/// Lets go of what [`hold`] held, and destroys what the game destroyed
/// meanwhile and no other queued pipeline still names.
fn release(names: &[u64]) {
    if names.is_empty() {
        return;
    }
    let mut due = Vec::new();
    if let Ok(mut held) = HELD.lock() {
        let held = held.get_or_insert_with(HashMap::new);
        for &name in names {
            let Some(entry) = held.get_mut(&name) else {
                continue;
            };
            entry.by = entry.by.saturating_sub(1);
            if entry.by == 0 {
                if let Some((destroy, device)) = held.remove(&name).and_then(|e| e.destroy) {
                    due.push((destroy, device, name));
                }
            }
        }
        HOLDING.store(held.len(), Ordering::Release);
    }
    // Outside the lock: a driver's destruction may take its own.
    for (destroy, device, name) in due {
        destroy_object(destroy, device, name);
    }
}

fn destroy_object(destroy: u64, device: u64, object: u64) {
    if destroy == 0 {
        return;
    }
    // SAFETY: the loader's vkDestroyShaderModule, vkDestroyPipelineLayout, or
    // vkDestroyRenderPass, which share one signature, for an object the game
    // asked to destroy; objects are destroyed without the guest's allocation
    // callbacks, as pipelines are.
    let destroy: extern "C" fn(u64, u64, u64) = unsafe { std::mem::transmute(destroy as usize) };
    destroy(device, object, 0);
}

/// The game's `vkDestroyShaderModule`, `vkDestroyPipelineLayout`, or
/// `vkDestroyRenderPass` of `object`, with the loader's function `destroy`:
/// true if a queued pipeline still names it, and its destruction waits.
pub(crate) fn destroy_named(device: u64, destroy: u64, object: u64) -> bool {
    if HOLDING.load(Ordering::Acquire) == 0 {
        return false;
    }
    let Ok(mut held) = HELD.lock() else {
        return false;
    };
    match held.as_mut().and_then(|h| h.get_mut(&object)) {
        Some(entry) if entry.by > 0 => {
            entry.destroy = Some((destroy, device));
            DESTROYS_DEFERRED.fetch_add(1, Ordering::Relaxed);
            true
        }
        _ => false,
    }
}

static DESTROYS_DEFERRED: AtomicU64 = AtomicU64::new(0);

// --- Workers and stand-ins -------------------------------------------------------

/// The pipeline a worker made, when it is done.
type Made = Option<(i32, u64)>;

/// What a creation and the game share: the worker's result, and the stand-in
/// the game got if it stopped waiting.
#[derive(Debug, Default)]
struct Slot {
    made: Made,
    stand_in: Option<u64>,
}

struct Job {
    device: u64,
    create: u64,
    destroy: u64,
    info: Owned,
    slot: Arc<(Mutex<Slot>, Condvar)>,
}

/// A stand-in's pipeline: still compiling, made, or failed; and whether the
/// game destroyed the stand-in meanwhile.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Pipeline {
    Compiling { destroyed: bool },
    Made(u64),
    Failed,
}

/// The stand-ins the game holds, by handle.
static STAND_INS: RwLock<Option<HashMap<u64, Pipeline>>> = RwLock::new(None);
/// How many stand-ins exist: binds look a pipeline up only when any does.
static LIVE: AtomicUsize = AtomicUsize::new(0);
/// How many stand-ins' pipelines are still compiling.
static COMPILING: AtomicUsize = AtomicUsize::new(0);
/// The command buffers whose bound pipeline is still compiling: their draws
/// are left out.
static SKIPPING: Mutex<Option<HashSet<u64>>> = Mutex::new(None);
static SKIPPING_ANY: AtomicUsize = AtomicUsize::new(0);
/// What was deferred and left out, for the log.
static DEFERRED: AtomicU64 = AtomicU64::new(0);
static SKIPPED_DRAWS: AtomicU64 = AtomicU64::new(0);

fn workers() -> &'static Mutex<mpsc::Sender<Job>> {
    static QUEUE: OnceLock<Mutex<mpsc::Sender<Job>>> = OnceLock::new();
    QUEUE.get_or_init(|| {
        let (send, receive) = mpsc::channel::<Job>();
        let receive = Arc::new(Mutex::new(receive));
        for i in 0..WORKERS {
            let receive = Arc::clone(&receive);
            let _ = std::thread::Builder::new()
                .name(format!("cs2metal-pipelines-{i}"))
                .spawn(move || {
                    loop {
                        let job = match receive.lock() {
                            Ok(r) => match r.recv() {
                                Ok(job) => job,
                                Err(_) => return,
                            },
                            Err(_) => return,
                        };
                        run(job);
                    }
                });
        }
        Mutex::new(send)
    })
}

/// A worker's part: creates the pipeline, then hands it to whoever holds the
/// slot, or to the stand-in table if the game stopped waiting.
fn run(job: Job) {
    // SAFETY: the loader's vkCreateGraphicsPipelines, with one description
    // this module owns; no pipeline cache, so that no worker shares one the
    // game may use from its own threads.
    let create: extern "C" fn(u64, u64, u32, u64, u64, *mut u64) -> i32 =
        unsafe { std::mem::transmute(job.create as usize) };
    let mut pipeline = 0u64;
    let started = std::time::Instant::now();
    let result = create(job.device, 0, 1, job.info.info(), 0, &mut pipeline);
    release(&job.info.names);
    drop(job.info);
    let (lock, done) = &*job.slot;
    let Ok(mut slot) = lock.lock() else { return };
    slot.made = Some((result, pipeline));
    if let Some(stand_in) = slot.stand_in {
        COMPILING.fetch_sub(1, Ordering::AcqRel);
        crate::pipelines::compiled_late(started.elapsed());
        let mut table = STAND_INS.write().ok();
        let entry = table
            .as_mut()
            .and_then(|t| t.as_mut())
            .and_then(|t| t.get_mut(&stand_in));
        match entry {
            Some(Pipeline::Compiling { destroyed: true }) => {
                destroy_real(job.destroy, job.device, result, pipeline);
                if let Some(t) = table.as_mut().and_then(|t| t.as_mut()) {
                    t.remove(&stand_in);
                }
                forget_stand_in(stand_in);
            }
            Some(entry) => {
                *entry = if result == VK_SUCCESS {
                    Pipeline::Made(pipeline)
                } else {
                    Pipeline::Failed
                };
            }
            None => destroy_real(job.destroy, job.device, result, pipeline),
        }
    }
    done.notify_all();
}

fn destroy_real(destroy: u64, device: u64, result: i32, pipeline: u64) {
    if result == VK_SUCCESS && pipeline != 0 && destroy != 0 {
        // SAFETY: the loader's vkDestroyPipeline, for a pipeline a worker made.
        let destroy: extern "C" fn(u64, u64, u64) =
            unsafe { std::mem::transmute(destroy as usize) };
        destroy(device, pipeline, 0);
    }
}

/// The waits of one frame. [`WAIT`] is what a frame may wait for workers in
/// all, not what each pipeline may: the game creates several in a frame, on
/// the thread that records it and on those beside it, and 20 ms for each made
/// frames of 40 to 85 ms (docs/ASYNC_PIPELINES_DECISION.md). Waits that
/// overlap, on two threads, are counted one after the other, so a frame with
/// many gives up sooner than it must.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Frame {
    /// When the frame began: the last present, or the first wait since.
    began: Duration,
    waited: Duration,
}

impl Frame {
    pub(crate) const fn new() -> Self {
        Self {
            began: Duration::ZERO,
            waited: Duration::ZERO,
        }
    }

    /// A present at `now` begins a frame.
    fn presented(&mut self, now: Duration) {
        *self = Self {
            began: now,
            waited: Duration::ZERO,
        };
    }

    /// How long a pipeline created at `now` may wait for its worker: what is
    /// left of the frame's [`WAIT`], and nothing while `compiling` pipelines
    /// are still with the workers.
    fn allowance(&mut self, now: Duration, compiling: usize) -> Duration {
        if now.saturating_sub(self.began) > FRAME_AT_MOST {
            self.presented(now);
        }
        if compiling == 0 {
            WAIT.saturating_sub(self.waited)
        } else {
            Duration::ZERO
        }
    }

    /// Counts a wait that took `spent`.
    fn waited(&mut self, spent: Duration) {
        self.waited = self.waited.saturating_add(spent);
    }
}

static FRAME: Mutex<Frame> = Mutex::new(Frame::new());

/// The time on the clock the frames are counted by.
fn now() -> Duration {
    static START: OnceLock<std::time::Instant> = OnceLock::new();
    START.get_or_init(std::time::Instant::now).elapsed()
}

/// The game presented a frame: the next one's waits are counted from nothing.
pub(crate) fn presented() {
    if let Ok(mut frame) = FRAME.lock() {
        frame.presented(now());
    }
}

/// A handle no driver object has: the address of a box of its own, kept until
/// the stand-in is destroyed.
fn new_stand_in() -> u64 {
    LIVE.fetch_add(1, Ordering::AcqRel);
    Box::into_raw(Box::new(0u64)) as u64
}

fn forget_stand_in(stand_in: u64) {
    LIVE.fetch_sub(1, Ordering::AcqRel);
    // SAFETY: a stand-in is the address new_stand_in leaked, given back once.
    drop(unsafe { Box::from_raw(stand_in as *mut u64) });
}

/// Creates one graphics pipeline from a copied description: the pipeline, if
/// the worker is done within what is left of the frame's [`WAIT`], else a
/// stand-in. `None` when nothing could be queued, which the caller then
/// creates as before.
pub(crate) fn create(device: u64, create: u64, destroy: u64, info: Owned) -> Option<(i32, u64)> {
    let slot = Arc::new((Mutex::new(Slot::default()), Condvar::new()));
    let queue = workers().lock().ok()?;
    // Before the worker can start: it lets go when it is done.
    hold(&info.names);
    let job = Job {
        device,
        create,
        destroy,
        info,
        slot: Arc::clone(&slot),
    };
    if let Err(mpsc::SendError(job)) = queue.send(job) {
        drop(queue);
        release(&job.info.names);
        return None;
    }
    drop(queue);
    let (lock, done) = &*slot;
    let guard = lock.lock().ok()?;
    let asked = now();
    let wait = FRAME.lock().map_or(Duration::ZERO, |mut frame| {
        frame.allowance(asked, COMPILING.load(Ordering::Acquire))
    });
    let (mut guard, _) = done
        .wait_timeout_while(guard, wait, |s| s.made.is_none())
        .ok()?;
    if !wait.is_zero()
        && let Ok(mut frame) = FRAME.lock()
    {
        frame.waited(now().saturating_sub(asked));
    }
    if let Some(made) = guard.made {
        return Some(made);
    }
    let stand_in = new_stand_in();
    COMPILING.fetch_add(1, Ordering::AcqRel);
    guard.stand_in = Some(stand_in);
    if let Ok(mut table) = STAND_INS.write() {
        table
            .get_or_insert_with(HashMap::new)
            .insert(stand_in, Pipeline::Compiling { destroyed: false });
    }
    DEFERRED.fetch_add(1, Ordering::Relaxed);
    Some((VK_SUCCESS, stand_in))
}

/// `VK_OBJECT_TYPE_PIPELINE`, for the debug names a game gives objects.
pub(crate) const OBJECT_TYPE_PIPELINE: u32 = 19;

/// What a debug name of a pipeline names: the pipeline itself, a stand-in's
/// pipeline once made, or nothing (the name is dropped) while it compiles.
pub(crate) fn named_object(object_type: u32, handle: u64) -> Option<u64> {
    if object_type != OBJECT_TYPE_PIPELINE {
        return Some(handle);
    }
    resolve(handle)
}

/// Pipelines left to the workers, draws left out, and destructions of objects
/// that waited for a worker, so far.
pub(crate) fn counts() -> (u64, u64, u64) {
    (
        DEFERRED.load(Ordering::Relaxed),
        SKIPPED_DRAWS.load(Ordering::Relaxed),
        DESTROYS_DEFERRED.load(Ordering::Relaxed),
    )
}

/// What a bind of `pipeline` binds: the pipeline itself, a stand-in's
/// pipeline once made, or nothing while it compiles (or failed).
pub(crate) fn resolve(pipeline: u64) -> Option<u64> {
    if LIVE.load(Ordering::Acquire) == 0 {
        return Some(pipeline);
    }
    // Every bind of every recording thread comes here while a stand-in lives:
    // readers do not wait for one another.
    let table = STAND_INS.read().ok()?;
    match table.as_ref().and_then(|t| t.get(&pipeline)) {
        None => Some(pipeline),
        Some(Pipeline::Made(real)) => Some(*real),
        Some(Pipeline::Compiling { .. } | Pipeline::Failed) => None,
    }
}

/// `vkDestroyPipeline` of a stand-in: true if it was one. Its pipeline is
/// destroyed now, or by the worker when it is done.
pub(crate) fn destroy(device: u64, destroy: u64, pipeline: u64) -> bool {
    if LIVE.load(Ordering::Acquire) == 0 {
        return false;
    }
    let Ok(mut table) = STAND_INS.write() else {
        return false;
    };
    let Some(table) = table.as_mut() else {
        return false;
    };
    match table.get(&pipeline).copied() {
        None => false,
        Some(Pipeline::Compiling { .. }) => {
            table.insert(pipeline, Pipeline::Compiling { destroyed: true });
            true
        }
        Some(Pipeline::Made(real)) => {
            table.remove(&pipeline);
            destroy_real(destroy, device, VK_SUCCESS, real);
            forget_stand_in(pipeline);
            true
        }
        Some(Pipeline::Failed) => {
            table.remove(&pipeline);
            forget_stand_in(pipeline);
            true
        }
    }
}

/// A graphics bind on a command buffer: whether its draws are left out from
/// here until the next bind.
pub(crate) fn note_bind(command_buffer: u64, bind_point: u32, skip: bool) {
    if bind_point != BIND_POINT_GRAPHICS {
        return;
    }
    if !skip && SKIPPING_ANY.load(Ordering::Acquire) == 0 {
        return;
    }
    let Ok(mut set) = SKIPPING.lock() else { return };
    let set = set.get_or_insert_with(HashSet::new);
    let changed = if skip {
        set.insert(command_buffer)
    } else {
        set.remove(&command_buffer)
    };
    if changed {
        SKIPPING_ANY.store(set.len(), Ordering::Release);
    }
}

/// Whether a draw on this command buffer is left out.
pub(crate) fn skips(command_buffer: u64) -> bool {
    if SKIPPING_ANY.load(Ordering::Acquire) == 0 {
        return false;
    }
    let skip = SKIPPING
        .lock()
        .ok()
        .is_some_and(|s| s.as_ref().is_some_and(|s| s.contains(&command_buffer)));
    if skip {
        SKIPPED_DRAWS.fetch_add(1, Ordering::Relaxed);
    }
    skip
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Builds the bytes of a structure: `size` bytes, its type at 0.
    fn structure(kind: u32, size: usize) -> Vec<u64> {
        let mut v = vec![0u64; size.div_ceil(8)];
        v[0] = u64::from(kind);
        v
    }

    fn put<T>(v: &mut [u64], offset: usize, value: T) {
        // SAFETY: the offset is inside the test's own buffer.
        unsafe {
            std::ptr::write_unaligned((v.as_mut_ptr() as *mut u8).add(offset) as *mut T, value)
        };
    }

    fn get<T: Copy>(at: u64, offset: u64) -> T {
        // SAFETY: the test reads inside a copy it holds.
        unsafe { read(at, offset) }
    }

    /// A description shaped like the game's: two stages, vertex input,
    /// multisampling, blending, dynamic state, rendering formats.
    struct Game {
        top: Vec<u64>,
        _parts: Vec<Vec<u64>>,
        _names: Vec<std::ffi::CString>,
    }

    fn game_like() -> Game {
        let mut parts = Vec::new();
        let names = vec![c"main_vs".to_owned(), c"main_ps".to_owned()];
        let mut keep = |v: Vec<u64>| {
            let at = v.as_ptr() as u64;
            parts.push(v);
            at
        };
        let mut stages = vec![0u64; 12];
        for (i, name) in names.iter().enumerate() {
            put(&mut stages, i * 48, s_type::SHADER_STAGE);
            put(&mut stages, i * 48 + 20, 1u32 << (i * 4));
            put(&mut stages, i * 48 + 24, 0x1000 + i as u64);
            put(&mut stages, i * 48 + 32, name.as_ptr() as u64);
        }
        let stages = keep(stages);
        let bindings = keep(vec![0x0000_000c_0000_0000, 0, 0]);
        let attributes = keep(vec![0x0000_006a_0000_0000, 0]);
        let mut vertex = structure(s_type::VERTEX_INPUT, 48);
        put(&mut vertex, 20, 1u32);
        put(&mut vertex, 24, bindings);
        put(&mut vertex, 32, 1u32);
        put(&mut vertex, 40, attributes);
        let vertex = keep(vertex);
        let mask = keep(vec![0xffff_ffff]);
        let mut multisample = structure(s_type::MULTISAMPLE, 48);
        put(&mut multisample, 20, 2u32);
        put(&mut multisample, 32, mask);
        let multisample = keep(multisample);
        let attachments = keep(vec![0x0f0f_0f0f; 4]);
        let mut blend = structure(s_type::COLOR_BLEND, 56);
        put(&mut blend, 28, 1u32);
        put(&mut blend, 32, attachments);
        let blend = keep(blend);
        let states = keep(vec![0x0000_0004_0000_0003, 0x0000_0006_0000_0005]);
        let mut dynamic = structure(s_type::DYNAMIC, 32);
        put(&mut dynamic, 20, 4u32);
        put(&mut dynamic, 24, states);
        let dynamic = keep(dynamic);
        let raster = keep(structure(s_type::RASTERIZATION, 64));
        let assembly = keep(structure(s_type::INPUT_ASSEMBLY, 32));
        let viewport = keep(structure(s_type::VIEWPORT, 48));
        let formats = keep(vec![0x0000_0061_0000_0025]);
        let mut rendering = structure(s_type::RENDERING, 40);
        put(&mut rendering, 20, 2u32);
        put(&mut rendering, 24, formats);
        put(&mut rendering, 32, 126u32);
        let rendering = keep(rendering);
        let mut top = structure(s_type::GRAPHICS_PIPELINE, 144);
        put(&mut top, 8, rendering);
        put(&mut top, 20, 2u32);
        put(&mut top, 24, stages);
        put(&mut top, 32, vertex);
        put(&mut top, 40, assembly);
        put(&mut top, 56, viewport);
        put(&mut top, 64, raster);
        put(&mut top, 72, multisample);
        put(&mut top, 88, blend);
        put(&mut top, 96, dynamic);
        put(&mut top, 104, 0xabcdu64);
        put(&mut top, 136, -1i32);
        Game {
            top,
            _parts: parts,
            _names: names,
        }
    }

    #[test]
    fn a_description_like_the_game_s_is_copied_whole() {
        let game = game_like();
        let original = game.top.as_ptr() as u64;
        // SAFETY: a valid description built above.
        let owned = unsafe { copy(original) }.expect("copied");
        let top = owned.info();
        assert_ne!(top, original);
        assert_eq!(get::<u32>(top, 0), s_type::GRAPHICS_PIPELINE);
        assert_eq!(get::<u64>(top, 104), 0xabcd, "the layout");
        assert_eq!(get::<i32>(top, 136), -1);
        // Every pointer now points into the copy, at the same contents.
        let stages = get::<u64>(top, 24);
        assert_ne!(stages, get::<u64>(original, 24));
        let name = get::<u64>(stages + 48, 32);
        // SAFETY: the copied name, NUL-terminated.
        let name = unsafe { std::ffi::CStr::from_ptr(name as *const std::ffi::c_char) };
        assert_eq!(name, c"main_ps");
        assert_eq!(get::<u64>(stages + 48, 24), 0x1001, "the module");
        let vertex = get::<u64>(top, 32);
        assert_eq!(get::<u64>(get::<u64>(vertex, 40), 0), 0x0000_006a_0000_0000);
        let multisample = get::<u64>(top, 72);
        assert_eq!(get::<u32>(get::<u64>(multisample, 32), 0), 0xffff_ffff);
        let blend = get::<u64>(top, 88);
        assert_eq!(get::<u64>(get::<u64>(blend, 32), 24), 0x0f0f_0f0f);
        let dynamic = get::<u64>(top, 96);
        assert_eq!(get::<u32>(get::<u64>(dynamic, 24), 12), 6);
        let rendering = get::<u64>(top, 8);
        assert_ne!(rendering, get::<u64>(original, 8));
        assert_eq!(get::<u32>(get::<u64>(rendering, 24), 4), 0x61);
        assert_eq!(get::<u32>(rendering, 32), 126);
        assert_eq!(get::<u64>(top, 48), 0, "no tessellation");
        assert_eq!(get::<u64>(top, 80), 0, "no depth state");
        drop(game);
        // The copy outlives the game's own memory.
        assert_eq!(
            get::<u32>(get::<u64>(get::<u64>(owned.info(), 96), 24), 0),
            3
        );
    }

    #[test]
    fn a_frame_waits_for_its_pipelines_twenty_milliseconds_in_all() {
        let ms = Duration::from_millis;
        let mut frame = Frame::new();
        frame.presented(ms(1000));
        // The first pipeline of a frame may wait as long as one ever did.
        assert_eq!(frame.allowance(ms(1001), 0), WAIT);
        frame.waited(ms(5));
        assert_eq!(frame.allowance(ms(1006), 0), ms(15));
        frame.waited(ms(12));
        assert_eq!(frame.allowance(ms(1018), 0), ms(3));
        // One that outlasts what was left: the rest of the frame waits for none.
        frame.waited(ms(3));
        assert_eq!(frame.allowance(ms(1021), 0), Duration::ZERO);
        frame.waited(ms(40));
        assert_eq!(frame.allowance(ms(1030), 0), Duration::ZERO);
        // The next frame starts from nothing.
        frame.presented(ms(1031));
        assert_eq!(frame.allowance(ms(1032), 0), WAIT);
        // While pipelines are with the workers no creation waits, as before.
        assert_eq!(frame.allowance(ms(1032), 3), Duration::ZERO);
    }

    #[test]
    fn waits_are_forgotten_when_no_frame_is_presented() {
        let ms = Duration::from_millis;
        let mut frame = Frame::new();
        frame.presented(ms(1000));
        frame.waited(WAIT);
        assert_eq!(frame.allowance(ms(1050), 0), Duration::ZERO);
        // A map loading presents nothing for seconds: its pipelines are not
        // all left to the workers for one wait long ago.
        assert_eq!(frame.allowance(ms(1101), 0), WAIT);
        frame.waited(WAIT);
        assert_eq!(frame.allowance(ms(1150), 0), Duration::ZERO);
        assert_eq!(frame.allowance(ms(1202), 0), WAIT);
    }

    #[test]
    fn a_pipeline_without_a_depth_buffer_never_draws_late() {
        let game = game_like();
        let late = |game: &Game| {
            // SAFETY: a valid description built above.
            unsafe { copy(game.top.as_ptr() as u64) }
                .expect("copied")
                .may_draw_late()
        };
        assert!(late(&game), "the world: a depth buffer");
        let rendering = get::<u64>(game.top.as_ptr() as u64, 8);
        // SAFETY: the rendering formats the test owns.
        unsafe { write(rendering, 32, 0u32) };
        assert!(!late(&game), "a weapon's finish: colour only");
        // SAFETY: as above.
        unsafe { write(rendering, 36, 127u32) };
        assert!(late(&game), "a stencil buffer alone");
        let mut game = game_like();
        put(&mut game.top, 8, 0u64);
        assert!(!late(&game), "no formats to tell by");
    }

    #[test]
    fn what_the_copier_does_not_know_is_left_to_the_old_way() {
        let mut game = game_like();
        put(&mut game.top, 16, 1u32);
        // SAFETY: a valid description.
        assert!(unsafe { copy(game.top.as_ptr() as u64) }.is_none(), "flags");
        let mut game = game_like();
        let mut other = structure(1_000_192_000, 32);
        put(&mut other, 8, 0u64);
        put(&mut game.top, 8, other.as_ptr() as u64);
        // SAFETY: a valid description with an unknown chain.
        let copied = unsafe { copy(game.top.as_ptr() as u64) };
        assert!(copied.is_none(), "an unknown chained structure");
        let mut game = game_like();
        put(&mut game.top, 128, 0x99u64);
        // SAFETY: a valid description naming a base pipeline.
        let copied = unsafe { copy(game.top.as_ptr() as u64) };
        assert!(copied.is_none(), "a derivative");
        let compute = structure(29, 96);
        // SAFETY: a structure of another type.
        let copied = unsafe { copy(compute.as_ptr() as u64) };
        assert!(copied.is_none(), "not a graphics pipeline");
    }

    #[test]
    fn draws_are_left_out_only_on_a_command_buffer_bound_to_a_compiling_pipeline() {
        assert!(!skips(0x51));
        note_bind(0x51, BIND_POINT_GRAPHICS, true);
        note_bind(0x52, 1, true);
        assert!(skips(0x51));
        assert!(!skips(0x52), "a compute bind skips nothing");
        assert!(!skips(0x53));
        note_bind(0x51, BIND_POINT_GRAPHICS, false);
        assert!(!skips(0x51));
    }

    #[test]
    fn a_stand_in_resolves_once_its_pipeline_is_made_and_is_destroyed_once() {
        let stand_in = new_stand_in();
        STAND_INS
            .write()
            .expect("lock")
            .get_or_insert_with(HashMap::new)
            .insert(stand_in, Pipeline::Compiling { destroyed: false });
        assert_eq!(resolve(stand_in), None);
        assert_eq!(resolve(0x777), Some(0x777), "another pipeline is itself");
        STAND_INS
            .write()
            .expect("lock")
            .as_mut()
            .expect("table")
            .insert(stand_in, Pipeline::Made(0x4242));
        assert_eq!(resolve(stand_in), Some(0x4242));
        assert!(destroy(0, 0, stand_in), "a made stand-in");
        assert!(!destroy(0, 0, stand_in), "only once");
    }

    #[test]
    fn a_copy_names_the_modules_and_the_layout_it_needs_alive() {
        let game = game_like();
        // SAFETY: a valid description built above.
        let owned = unsafe { copy(game.top.as_ptr() as u64) }.expect("copied");
        assert_eq!(owned.names, [0x1000, 0x1001, 0xabcd]);
    }

    /// Destructions the tests' stand-in for a loader function made.
    static DESTROYED: Mutex<Vec<(u64, u64)>> = Mutex::new(Vec::new());

    extern "C" fn record_destroy(device: u64, object: u64, _allocator: u64) {
        DESTROYED.lock().expect("lock").push((device, object));
    }

    fn destroyed(object: u64) -> usize {
        let all = DESTROYED.lock().expect("lock");
        all.iter().filter(|(_, o)| *o == object).count()
    }

    #[test]
    fn an_object_a_queued_pipeline_names_is_destroyed_by_its_last_worker() {
        let f = record_destroy as *const () as u64;
        let (module, layout, other) = (0x5_0001, 0x5_0002, 0x5_0003);
        // Two queued pipelines share the layout; one names the module.
        hold(&[module, layout]);
        hold(&[layout]);
        assert!(destroy_named(7, f, module), "named by a queued pipeline");
        assert!(destroy_named(7, f, layout));
        assert!(!destroy_named(7, f, other), "named by none");
        assert_eq!(destroyed(module), 0, "not under a worker");

        release(&[module, layout]);
        assert_eq!(destroyed(module), 1, "its last worker destroyed it");
        assert_eq!(destroyed(layout), 0, "another worker still needs it");
        release(&[layout]);
        assert_eq!(destroyed(layout), 1);
        assert!(
            DESTROYED.lock().expect("lock").contains(&(7, layout)),
            "on the game's device"
        );

        // Let go, an object is the game's again: destroyed when it asks.
        assert!(!destroy_named(7, f, layout));
        hold(&[other]);
        release(&[other]);
        assert_eq!(destroyed(other), 0, "never asked for");
    }

    /// The test's vkCreateGraphicsPipelines: waits for the gate, and reports
    /// whether the layout it was given was still alive when it was used.
    static GATE: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
    static LAYOUT_ALIVE_WHEN_USED: std::sync::atomic::AtomicBool =
        std::sync::atomic::AtomicBool::new(false);
    const SLOW_LAYOUT: u64 = 0x6_0abc;

    extern "C" fn slow_create(_: u64, _: u64, _: u32, _: u64, _: u64, out: *mut u64) -> i32 {
        while !GATE.load(Ordering::Acquire) {
            std::thread::sleep(Duration::from_millis(1));
        }
        LAYOUT_ALIVE_WHEN_USED.store(destroyed(SLOW_LAYOUT) == 0, Ordering::Release);
        // SAFETY: the worker's own handle.
        unsafe { *out = 0x6_7777 };
        VK_SUCCESS
    }

    #[test]
    fn a_layout_destroyed_while_its_pipeline_compiles_outlives_the_compile() {
        let mut game = game_like();
        put(&mut game.top, 104, SLOW_LAYOUT);
        // SAFETY: a valid description built above.
        let owned = unsafe { copy(game.top.as_ptr() as u64) }.expect("copied");
        let f = record_destroy as *const () as u64;
        let (status, stand_in) =
            create(9, slow_create as *const () as u64, f, owned).expect("queued");
        assert_eq!(status, VK_SUCCESS);
        // The game is done with the call: Vulkan lets it destroy the layout.
        assert!(destroy_named(9, f, SLOW_LAYOUT), "the destruction waits");
        drop(game);
        GATE.store(true, Ordering::Release);
        let start = std::time::Instant::now();
        while destroyed(SLOW_LAYOUT) == 0 {
            assert!(start.elapsed() < Duration::from_secs(10), "never destroyed");
            std::thread::sleep(Duration::from_millis(1));
        }
        assert!(LAYOUT_ALIVE_WHEN_USED.load(Ordering::Acquire));
        assert_eq!(destroyed(SLOW_LAYOUT), 1, "once");
        // The stand-in's pipeline, made by now or soon.
        while resolve(stand_in).is_none() {
            assert!(start.elapsed() < Duration::from_secs(10), "never made");
            std::thread::sleep(Duration::from_millis(1));
        }
        assert_eq!(resolve(stand_in), Some(0x6_7777));
        assert!(destroy(9, f, stand_in));
    }
}
