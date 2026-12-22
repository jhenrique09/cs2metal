//! The Vulkan bridge (roadmap step F2, docs/VULKAN_BRIDGE.md).
//!
//! The renderer loads `libvulkan.so.1` and reaches every function through
//! `vkGetInstanceProcAddr`. cs2metal serves its shim at that name; the shim's
//! constructor asks the host, through the private system call `0x43530003`, to
//! fill its table with entries into the macOS Vulkan loader, with MoltenVK beneath
//! it. Every function pointer the loader hands out reaches the guest as a host
//! thunk. Handles and structures cross unchanged: both sides are x86-64 System V.
//!
//! Three calls are adjusted on the way. `vkCreateInstance` enables portability
//! enumeration, without which the loader hides MoltenVK, and drops extensions the
//! host does not have. `vkCreateDevice` enables `VK_KHR_portability_subset`,
//! which the specification requires on a device that offers it. A debug
//! messenger's callback is guest code and is called through the guest thunk.

use std::collections::HashSet;
use std::ffi::{CStr, CString, c_char};
use std::sync::Mutex;

use crate::bridge::Bridge;
use crate::present;

/// The private system call the shim makes.
pub(crate) const BIND_VULKAN: u64 = 0x4353_0003;

/// Where the shim lives, set at start.
pub(crate) static SHIM: Mutex<Option<CString>> = Mutex::new(None);

/// The guest paths the shim answers for: the loader's names.
pub(crate) fn redirect(path: &CStr) -> Option<CString> {
    let bytes = path.to_bytes();
    let name = bytes.rsplit(|&b| b == b'/').next().unwrap_or(bytes);
    matches!(name, b"libvulkan.so.1" | b"libvulkan.so")
        .then(|| SHIM.lock().ok().and_then(|s| s.clone()))
        .flatten()
}

struct State {
    bridge: Bridge,
    get_instance_proc_addr: usize,
    get_device_proc_addr: usize,
}

// SAFETY: the raw handles are used only under the STATE lock.
unsafe impl Send for State {}

static STATE: Mutex<Option<State>> = Mutex::new(None);

type GetProcAddr = extern "C" fn(u64, *const c_char) -> u64;

const VK_SUCCESS: i32 = 0;
const VK_ERROR_INITIALIZATION_FAILED: i32 = -3;
const PORTABILITY_ENUMERATION: &CStr = c"VK_KHR_portability_enumeration";
const PORTABILITY_SUBSET: &CStr = c"VK_KHR_portability_subset";
const ENUMERATE_PORTABILITY_BIT: u32 = 0x1;
const DEBUG_UTILS_MESSENGER_CREATE_INFO: u32 = 1_000_128_004;
const DEBUG_REPORT_CALLBACK_CREATE_INFO: u32 = 1_000_011_000;

fn tracing() -> bool {
    static ON: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *ON.get_or_init(|| std::env::var_os("CS2METAL_VULKAN_TRACE").is_some())
}

/// Whether the trace counts calls: it does unless `CS2METAL_VULKAN_TRACE` is
/// `pacing`, which keeps the reports on presents and leaves every other entry
/// as it is without a trace, for measuring the pace itself.
fn counting_value(value: Option<&std::ffi::OsStr>) -> bool {
    value.is_some_and(|value| value != "pacing")
}

fn counting() -> bool {
    static ON: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *ON.get_or_init(|| counting_value(std::env::var_os("CS2METAL_VULKAN_TRACE").as_deref()))
}

fn host_entry(f: u64) -> u64 {
    if f == 0 {
        return 0;
    }
    STATE
        .lock()
        .ok()
        .and_then(|mut s| s.as_mut().and_then(|s| s.bridge.host(f).ok()))
        .unwrap_or(0)
}

fn guest_entry(f: u64) -> u64 {
    if f == 0 {
        return 0;
    }
    STATE
        .lock()
        .ok()
        .and_then(|mut s| s.as_mut().and_then(|s| s.bridge.guest(f).ok()))
        .unwrap_or(0)
}

fn real(which: fn(&State) -> usize) -> usize {
    STATE
        .lock()
        .ok()
        .and_then(|s| s.as_ref().map(which))
        .unwrap_or(0)
}

/// A host function of the loader, by name, for `instance` (0 for the global
/// ones).
fn loader_function(instance: u64, name: &CStr) -> u64 {
    let gipa = real(|s| s.get_instance_proc_addr);
    if gipa == 0 {
        return 0;
    }
    // SAFETY: the loader's vkGetInstanceProcAddr.
    let gipa: GetProcAddr = unsafe { std::mem::transmute(gipa) };
    gipa(instance, name.as_ptr())
}

/// The host wrapper for a function the bridge adjusts, by name.
fn wrapper(name: &[u8]) -> Option<u64> {
    let f: *const () = match name {
        b"vkGetInstanceProcAddr" | b"vk_icdGetInstanceProcAddr" => {
            get_instance_proc_addr as *const ()
        }
        b"vkGetDeviceProcAddr" => get_device_proc_addr as *const (),
        b"vkCreateInstance" => create_instance as *const (),
        b"vkCreateDevice" => create_device as *const (),
        b"vkCreateDebugUtilsMessengerEXT" => create_debug_utils_messenger as *const (),
        b"vkCreateDebugReportCallbackEXT" => create_debug_report_callback as *const (),
        b"vkEnumerateDeviceExtensionProperties" => enumerate_device_extensions as *const (),
        b"vkCmdBindDescriptorSets" => bind_descriptor_sets as *const (),
        b"vkBeginCommandBuffer" if crate::record::enabled() => begin_command_buffer as *const (),
        b"vkEndCommandBuffer" if crate::record::enabled() => end_command_buffer as *const (),
        b"vkResetCommandBuffer" if crate::record::enabled() => reset_command_buffer as *const (),
        b"vkFreeCommandBuffers" if crate::record::enabled() => free_command_buffers as *const (),
        b"vkCreateSwapchainKHR" => create_swapchain as *const (),
        b"vkCreateGraphicsPipelines" => create_graphics_pipelines as *const (),
        b"vkCreateComputePipelines" => create_compute_pipelines as *const (),
        b"vkDestroyPipeline" if crate::async_pipelines::enabled() => destroy_pipeline as *const (),
        b"vkDestroyShaderModule" if crate::async_pipelines::enabled() => {
            destroy_shader_module as *const ()
        }
        b"vkDestroyPipelineLayout" if crate::async_pipelines::enabled() => {
            destroy_pipeline_layout as *const ()
        }
        b"vkDestroyRenderPass" if crate::async_pipelines::enabled() => {
            destroy_render_pass as *const ()
        }
        b"vkCmdBindPipeline" if crate::async_pipelines::enabled() => bind_pipeline as *const (),
        b"vkSetDebugUtilsObjectNameEXT" if crate::async_pipelines::enabled() => {
            set_debug_utils_object_name as *const ()
        }
        b"vkSetDebugUtilsObjectTagEXT" if crate::async_pipelines::enabled() => {
            set_debug_utils_object_tag as *const ()
        }
        b"vkDebugMarkerSetObjectNameEXT" if crate::async_pipelines::enabled() => {
            debug_marker_set_object_name as *const ()
        }
        b"vkDebugMarkerSetObjectTagEXT" if crate::async_pipelines::enabled() => {
            debug_marker_set_object_tag as *const ()
        }
        b"vkCmdDraw" if crate::async_pipelines::enabled() => draw as *const (),
        b"vkCmdDrawIndexed" if crate::async_pipelines::enabled() => draw_indexed as *const (),
        b"vkCmdDrawIndirect" if crate::async_pipelines::enabled() => draw_indirect as *const (),
        b"vkCmdDrawIndexedIndirect" if crate::async_pipelines::enabled() => {
            draw_indexed_indirect as *const ()
        }
        b"vkCmdDrawIndirectCount" | b"vkCmdDrawIndirectCountKHR" | b"vkCmdDrawIndirectCountAMD"
            if crate::async_pipelines::enabled() =>
        {
            draw_indirect_count as *const ()
        }
        b"vkCmdDrawIndexedIndirectCount"
        | b"vkCmdDrawIndexedIndirectCountKHR"
        | b"vkCmdDrawIndexedIndirectCountAMD"
            if crate::async_pipelines::enabled() =>
        {
            draw_indexed_indirect_count as *const ()
        }
        b"vkGetSwapchainImagesKHR" => get_swapchain_images as *const (),
        b"vkDestroySwapchainKHR" => destroy_swapchain as *const (),
        b"vkCmdBlitImage" => blit_image as *const (),
        b"vkCmdCopyImage" => copy_image as *const (),
        b"vkCmdResolveImage" => resolve_image as *const (),
        b"vkCreateImage" if tracing() => create_image as *const (),
        b"vkCreateDescriptorUpdateTemplate" | b"vkCreateDescriptorUpdateTemplateKHR"
            if tracing() =>
        {
            create_descriptor_update_template as *const ()
        }
        b"vkUpdateDescriptorSetWithTemplate" | b"vkUpdateDescriptorSetWithTemplateKHR"
            if tracing() =>
        {
            update_descriptor_set_with_template as *const ()
        }
        b"vkDestroyImage" if tracing() => destroy_image as *const (),
        b"vkCreateImageView" if tracing() => create_image_view as *const (),
        b"vkDestroyImageView" if tracing() => destroy_image_view as *const (),
        b"vkCmdBeginRendering" if tracing() => begin_rendering as *const (),
        b"vkCmdBeginRenderingKHR" if tracing() => begin_rendering_khr as *const (),
        b"vkAcquireNextImageKHR" if tracing() => acquire_next_image as *const (),
        b"vkQueuePresentKHR" if tracing() => queue_present as *const (),
        b"vkQueuePresentKHR" if crate::async_pipelines::enabled() => present as *const (),
        _ => return None,
    };
    Some(f as u64)
}

/// What the guest gets for a function the loader made: the wrapper's entry, or
/// the loader's own function behind a host thunk.
fn guest_function(name: &CStr, host: u64) -> u64 {
    let always = matches!(
        name.to_bytes(),
        b"vkGetInstanceProcAddr" | b"vk_icdGetInstanceProcAddr"
    );
    if host == 0 && !always {
        return 0;
    }
    let real = match name.to_bytes() {
        b"vkCmdBindDescriptorSets" => Some(&BIND_DESCRIPTOR_SETS),
        b"vkCmdBlitImage" => Some(&BLIT_IMAGE),
        b"vkCmdCopyImage" => Some(&COPY_IMAGE),
        b"vkCmdResolveImage" => Some(&RESOLVE_IMAGE),
        b"vkCmdBeginRendering" => Some(&BEGIN_RENDERING),
        b"vkCmdBeginRenderingKHR" => Some(&BEGIN_RENDERING_KHR),
        b"vkBeginCommandBuffer" => Some(&BEGIN_COMMAND_BUFFER),
        b"vkEndCommandBuffer" => Some(&END_COMMAND_BUFFER),
        b"vkResetCommandBuffer" => Some(&RESET_COMMAND_BUFFER),
        b"vkFreeCommandBuffers" => Some(&FREE_COMMAND_BUFFERS),
        b"vkCmdBindPipeline" => Some(&BIND_PIPELINE),
        b"vkQueuePresentKHR" => Some(&QUEUE_PRESENT),
        b"vkCmdDraw" => Some(&DRAW),
        b"vkCmdDrawIndexed" => Some(&DRAW_INDEXED),
        b"vkCmdDrawIndirect" => Some(&DRAW_INDIRECT),
        b"vkCmdDrawIndexedIndirect" => Some(&DRAW_INDEXED_INDIRECT),
        b"vkCmdDrawIndirectCount" | b"vkCmdDrawIndirectCountKHR" | b"vkCmdDrawIndirectCountAMD" => {
            Some(&DRAW_INDIRECT_COUNT)
        }
        b"vkCmdDrawIndexedIndirectCount"
        | b"vkCmdDrawIndexedIndirectCountKHR"
        | b"vkCmdDrawIndexedIndirectCountAMD" => Some(&DRAW_INDEXED_INDIRECT_COUNT),
        _ => None,
    };
    if let Some(real) = real {
        real.store(host, std::sync::atomic::Ordering::Release);
    }
    let adjusted = wrapper(name.to_bytes());
    let traced = (counting() && host != 0)
        .then(|| traced_wrapper(name.to_bytes(), host))
        .flatten();
    let bridged = match traced.or(adjusted) {
        Some(w) => host_entry(w),
        None => host_entry(host),
    };
    let entry = recorded_entry(name.to_bytes(), adjusted.unwrap_or(host), bridged);
    if counting() {
        return counted_entry(name, entry);
    }
    entry
}

/// What the guest gets for a command recorded into a command buffer, where
/// commands are recorded on its side of the bridge (see [`crate::record`]):
/// the recording function for one that is recorded, and for any other the
/// bridged entry behind a flush of what was recorded before it. `real` is the
/// host function a replay calls, `bridged` the entry the guest would have been
/// given.
fn recorded_entry(name: &[u8], real: u64, bridged: u64) -> u64 {
    if !crate::record::enabled() || !crate::record::is_command(name) || bridged == 0 {
        return bridged;
    }
    if let Some(recording) = crate::record::command(name, real, bridged) {
        return recording;
    }
    let before = crate::record::flush_pending as *const () as u64;
    STATE
        .lock()
        .ok()
        .and_then(|mut s| {
            s.as_mut()
                .and_then(|s| s.bridge.preceded(before, bridged).ok())
        })
        .unwrap_or(bridged)
}

/// The loader's functions that begin, end, and reset a command buffer, recorded
/// when the guest asks for them.
static BEGIN_COMMAND_BUFFER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static END_COMMAND_BUFFER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static RESET_COMMAND_BUFFER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static FREE_COMMAND_BUFFERS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// `vkFreeCommandBuffers(device, pool, count, commandBuffers)`: each command
/// buffer gives up its stream, so that the table of streams holds only the
/// command buffers that exist.
extern "C" fn free_command_buffers(device: u64, pool: u64, count: u32, buffers: *const u64) {
    let real = FREE_COMMAND_BUFFERS.load(std::sync::atomic::Ordering::Acquire);
    if real == 0 {
        return;
    }
    if !buffers.is_null() {
        for i in 0..count as usize {
            // SAFETY: the guest passes `count` handles.
            crate::record::free(unsafe { *buffers.add(i) });
        }
    }
    // SAFETY: the loader's vkFreeCommandBuffers.
    let real: extern "C" fn(u64, u64, u32, *const u64) =
        unsafe { std::mem::transmute(real as usize) };
    real(device, pool, count, buffers);
}

/// `vkBeginCommandBuffer(commandBuffer, beginInfo)`: the command buffer gets its
/// stream, empty.
extern "C" fn begin_command_buffer(command_buffer: u64, info: u64) -> i32 {
    let real = BEGIN_COMMAND_BUFFER.load(std::sync::atomic::Ordering::Acquire);
    if real == 0 {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    crate::record::begin(command_buffer);
    // SAFETY: the loader's vkBeginCommandBuffer.
    let real: extern "C" fn(u64, u64) -> i32 = unsafe { std::mem::transmute(real as usize) };
    real(command_buffer, info)
}

/// `vkEndCommandBuffer(commandBuffer)`: what was recorded reaches the driver
/// here, in order, before the end itself.
extern "C" fn end_command_buffer(command_buffer: u64) -> i32 {
    let real = END_COMMAND_BUFFER.load(std::sync::atomic::Ordering::Acquire);
    if real == 0 {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    crate::record::flush_host(command_buffer);
    // SAFETY: the loader's vkEndCommandBuffer.
    let real: extern "C" fn(u64) -> i32 = unsafe { std::mem::transmute(real as usize) };
    real(command_buffer)
}

/// `vkResetCommandBuffer(commandBuffer, flags)`: what was recorded is dropped,
/// as the driver drops its own.
extern "C" fn reset_command_buffer(command_buffer: u64, flags: u32) -> i32 {
    let real = RESET_COMMAND_BUFFER.load(std::sync::atomic::Ordering::Acquire);
    if real == 0 {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    crate::record::discard(command_buffer);
    // SAFETY: the loader's vkResetCommandBuffer.
    let real: extern "C" fn(u64, u32) -> i32 = unsafe { std::mem::transmute(real as usize) };
    real(command_buffer, flags)
}

/// The calls the guest made of each Vulkan function since the last report, for
/// the trace. A counter lives for the process: the entry that counts holds its
/// address.
static CALLS: Mutex<Vec<(String, &'static std::sync::atomic::AtomicU64)>> = Mutex::new(Vec::new());

/// `entry` behind a stub that counts the calls of `name`; `entry` itself if the
/// stub cannot be made.
fn counted_entry(name: &CStr, entry: u64) -> u64 {
    if entry == 0 {
        return 0;
    }
    let name = name.to_string_lossy();
    let counter: &'static std::sync::atomic::AtomicU64 = {
        let Ok(mut calls) = CALLS.lock() else {
            return entry;
        };
        match calls.iter().find(|(n, _)| *n == name) {
            Some((_, counter)) => counter,
            None => {
                let counter = Box::leak(Box::new(std::sync::atomic::AtomicU64::new(0)));
                calls.push((name.into_owned(), counter));
                counter
            }
        }
    };
    let counter = std::ptr::from_ref(counter) as u64;
    STATE
        .lock()
        .ok()
        .and_then(|mut s| {
            s.as_mut()
                .and_then(|s| s.bridge.counted(entry, counter).ok())
        })
        .unwrap_or(entry)
}

/// How many functions a report of calls names at most.
const CALLS_NAMED: usize = 48;

/// The report's line for the calls of a period in which `presents` frames were
/// presented: the functions called most, as calls a present, and the sum.
fn calls_line(counts: &mut Vec<(String, u64)>, presents: usize) -> Option<String> {
    counts.retain(|(_, n)| *n > 0);
    if counts.is_empty() || presents == 0 {
        return None;
    }
    counts.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    let per = |n: u64| n as f64 / presents as f64;
    let total: u64 = counts.iter().map(|(_, n)| n).sum();
    let named = counts
        .iter()
        .take(CALLS_NAMED)
        .map(|(name, n)| format!("{name} {:.1}", per(*n)))
        .collect::<Vec<_>>()
        .join(", ");
    Some(format!(
        "cs2metal: vulkan calls a present: {:.0} in all, of {} functions: {named}",
        per(total),
        counts.len()
    ))
}

/// The report's line for what the recorder did in a period of `presents`
/// frames: commands recorded on the guest's side, the flushes that took them
/// across the bridge, and commands that crossed by themselves.
fn recorded_line(
    (recorded, flushes, direct): (u64, u64, u64),
    streams: usize,
    presents: usize,
) -> Option<String> {
    if presents == 0 || recorded + flushes + direct == 0 {
        return None;
    }
    let per = |n: u64| n as f64 / presents as f64;
    Some(format!(
        "cs2metal: vulkan commands a present: {:.0} recorded without a crossing, replayed in \
         {:.1} flushes; {:.1} not recordable as they were; {streams} command buffers have a \
         stream",
        per(recorded),
        per(flushes),
        per(direct)
    ))
}

/// Takes the counts since the last report.
fn take_calls() -> Vec<(String, u64)> {
    CALLS.lock().map_or_else(
        |_| Vec::new(),
        |calls| {
            calls
                .iter()
                .map(|(name, counter)| {
                    (
                        name.clone(),
                        counter.swap(0, std::sync::atomic::Ordering::Relaxed),
                    )
                })
                .collect()
        },
    )
}

/// `vkGetInstanceProcAddr(instance, name)`.
extern "C" fn get_instance_proc_addr(instance: u64, name: *const c_char) -> u64 {
    if name.is_null() {
        return 0;
    }
    // SAFETY: the guest passes a C string.
    let name = unsafe { CStr::from_ptr(name) };
    guest_function(name, loader_function(instance, name))
}

/// `vkGetDeviceProcAddr(device, name)`.
extern "C" fn get_device_proc_addr(device: u64, name: *const c_char) -> u64 {
    let gdpa = real(|s| s.get_device_proc_addr);
    if name.is_null() || gdpa == 0 {
        return 0;
    }
    // SAFETY: the loader's vkGetDeviceProcAddr, and a C string from the guest.
    let (gdpa, name): (GetProcAddr, &CStr) = unsafe {
        (
            std::mem::transmute::<usize, GetProcAddr>(gdpa),
            CStr::from_ptr(name),
        )
    };
    guest_function(name, gdpa(device, name.as_ptr()))
}

/// The C strings of a `count`-long array of pointers.
///
/// # Safety
///
/// `list` must be null or hold `count` pointers to C strings.
unsafe fn strings<'a>(list: u64, count: u32) -> Vec<&'a CStr> {
    if list == 0 {
        return Vec::new();
    }
    (0..u64::from(count))
        // SAFETY: the caller's contract.
        .map(|i| unsafe { CStr::from_ptr(*((list + 8 * i) as *const *const c_char)) })
        .collect()
}

/// The extension names an enumeration function reports.
fn extension_names(enumerate: impl Fn(*mut u32, *mut u8) -> i32) -> HashSet<CString> {
    const PROPERTIES: usize = 260; // VkExtensionProperties: a 256-byte name, a version
    let mut count = 0u32;
    if enumerate(&mut count, std::ptr::null_mut()) != VK_SUCCESS {
        return HashSet::new();
    }
    let mut buf = vec![0u8; PROPERTIES * count as usize];
    if enumerate(&mut count, buf.as_mut_ptr()) < 0 {
        return HashSet::new();
    }
    buf.chunks(PROPERTIES)
        .take(count as usize)
        .filter_map(|p| {
            CStr::from_bytes_until_nul(&p[..256])
                .ok()
                .map(CStr::to_owned)
        })
        .collect()
}

fn join(names: &[&CStr]) -> String {
    names
        .iter()
        .map(|n| n.to_string_lossy())
        .collect::<Vec<_>>()
        .join(" ")
}

/// Swaps the guest callbacks in the debug structures of a `pNext` chain for
/// their guest entries, returning what to restore after the call.
///
/// # Safety
///
/// `next` must be null or a valid Vulkan structure chain in guest memory.
unsafe fn wrap_debug_callbacks(mut next: u64) -> Vec<(u64, u64)> {
    let mut saved = Vec::new();
    while next != 0 {
        // SAFETY: every Vulkan structure starts with sType and pNext.
        let (kind, following) = unsafe {
            (
                std::ptr::read_unaligned(next as *const u32),
                std::ptr::read_unaligned((next + 8) as *const u64),
            )
        };
        let field = match kind {
            DEBUG_UTILS_MESSENGER_CREATE_INFO => Some(next + 32),
            DEBUG_REPORT_CALLBACK_CREATE_INFO => Some(next + 24),
            _ => None,
        };
        if let Some(field) = field {
            // SAFETY: the callback field of the structure just identified.
            unsafe {
                let callback = std::ptr::read_unaligned(field as *const u64);
                saved.push((field, callback));
                std::ptr::write_unaligned(field as *mut u64, guest_entry(callback));
            }
        }
        next = following;
    }
    saved
}

/// # Safety
///
/// `saved` must come from [`wrap_debug_callbacks`] on structures still alive.
unsafe fn restore(saved: Vec<(u64, u64)>) {
    for (field, value) in saved {
        // SAFETY: the caller's contract.
        unsafe { std::ptr::write_unaligned(field as *mut u64, value) };
    }
}

/// `vkCreateInstance(info, allocator, instance)`.
extern "C" fn create_instance(info: u64, _allocator: u64, out: u64) -> i32 {
    let create = loader_function(0, c"vkCreateInstance");
    let enumerate = loader_function(0, c"vkEnumerateInstanceExtensionProperties");
    if info == 0 || create == 0 || enumerate == 0 {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    // SAFETY: the loader's vkEnumerateInstanceExtensionProperties.
    let enumerate: extern "C" fn(*const c_char, *mut u32, *mut u8) -> i32 =
        unsafe { std::mem::transmute(enumerate as usize) };
    let available = extension_names(|n, p| enumerate(std::ptr::null(), n, p));
    // VkInstanceCreateInfo: flags at 16, extension count at 48, names at 56.
    let mut copy = [0u8; 64];
    // SAFETY: the guest passes a VkInstanceCreateInfo of 64 bytes.
    unsafe { std::ptr::copy_nonoverlapping(info as *const u8, copy.as_mut_ptr(), 64) };
    let word = |o: usize| u64::from_le_bytes(copy[o..o + 8].try_into().unwrap_or([0; 8]));
    let (next, names) = (word(8), word(56));
    let count = u32::from_le_bytes(copy[48..52].try_into().unwrap_or([0; 4]));
    // SAFETY: the create info's extension names.
    let requested = unsafe { strings(names, count) };
    let (mut kept, dropped): (Vec<&CStr>, Vec<&CStr>) =
        requested.iter().partition(|n| available.contains(**n));
    let portability = available.contains(PORTABILITY_ENUMERATION);
    if portability && !kept.contains(&PORTABILITY_ENUMERATION) {
        kept.push(PORTABILITY_ENUMERATION);
    }
    if tracing() || !dropped.is_empty() {
        eprintln!(
            "cs2metal: vkCreateInstance: extensions {}{}",
            join(&requested),
            if dropped.is_empty() {
                String::new()
            } else {
                format!("; dropped, absent on the host: {}", join(&dropped))
            }
        );
    }
    let pointers: Vec<*const c_char> = kept.iter().map(|n| n.as_ptr()).collect();
    let mut flags = u32::from_le_bytes(copy[16..20].try_into().unwrap_or([0; 4]));
    if portability {
        flags |= ENUMERATE_PORTABILITY_BIT;
    }
    copy[16..20].copy_from_slice(&flags.to_le_bytes());
    copy[48..52].copy_from_slice(&(pointers.len() as u32).to_le_bytes());
    copy[56..64].copy_from_slice(&(pointers.as_ptr() as u64).to_le_bytes());
    // SAFETY: the create info's pNext chain.
    let saved = unsafe { wrap_debug_callbacks(next) };
    // SAFETY: the loader's vkCreateInstance, with the adjusted copy. Allocation
    // callbacks are guest code and are not passed: the loader uses its own.
    let create: extern "C" fn(*const u8, u64, u64) -> i32 =
        unsafe { std::mem::transmute(create as usize) };
    let result = create(copy.as_ptr(), 0, out);
    // SAFETY: the structures wrapped above.
    unsafe { restore(saved) };
    if result == VK_SUCCESS {
        remember_instance(out);
    }
    if tracing() || result != VK_SUCCESS {
        eprintln!("cs2metal: vkCreateInstance returned {result}");
    }
    result
}

/// `vkCreateDevice(physical_device, info, allocator, device)`.
extern "C" fn create_device(physical: u64, info: u64, _allocator: u64, out: u64) -> i32 {
    // vkCreateDevice and vkEnumerateDeviceExtensionProperties are instance-level;
    // the loader dispatches them by the physical device's instance, so a null
    // instance does not do. They are looked up through the trampolines instead.
    let create = loader_function(INSTANCE.lock().map_or(0, |i| *i), c"vkCreateDevice");
    let enumerate = loader_function(
        INSTANCE.lock().map_or(0, |i| *i),
        c"vkEnumerateDeviceExtensionProperties",
    );
    if info == 0 || create == 0 || enumerate == 0 {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    // SAFETY: the loader's vkEnumerateDeviceExtensionProperties.
    let enumerate: extern "C" fn(u64, *const c_char, *mut u32, *mut u8) -> i32 =
        unsafe { std::mem::transmute(enumerate as usize) };
    let available = extension_names(|n, p| enumerate(physical, std::ptr::null(), n, p));
    // VkDeviceCreateInfo: extension count at 48, names at 56; 72 bytes.
    let mut copy = [0u8; 72];
    // SAFETY: the guest passes a VkDeviceCreateInfo of 72 bytes.
    unsafe { std::ptr::copy_nonoverlapping(info as *const u8, copy.as_mut_ptr(), 72) };
    let count = u32::from_le_bytes(copy[48..52].try_into().unwrap_or([0; 4]));
    let names = u64::from_le_bytes(copy[56..64].try_into().unwrap_or([0; 8]));
    // SAFETY: the create info's extension names.
    let requested = unsafe { strings(names, count) };
    let mut kept = requested.clone();
    if available.contains(PORTABILITY_SUBSET) && !kept.contains(&PORTABILITY_SUBSET) {
        kept.push(PORTABILITY_SUBSET);
    }
    let missing: Vec<&CStr> = requested
        .iter()
        .copied()
        .filter(|n| !available.contains(*n))
        .collect();
    if tracing() || !missing.is_empty() {
        eprintln!(
            "cs2metal: vkCreateDevice: extensions {}{}",
            join(&requested),
            if missing.is_empty() {
                String::new()
            } else {
                format!("; absent on the device: {}", join(&missing))
            }
        );
    }
    let pointers: Vec<*const c_char> = kept.iter().map(|n| n.as_ptr()).collect();
    copy[48..52].copy_from_slice(&(pointers.len() as u32).to_le_bytes());
    copy[56..64].copy_from_slice(&(pointers.as_ptr() as u64).to_le_bytes());
    // SAFETY: the loader's vkCreateDevice, with the adjusted copy.
    let create: extern "C" fn(u64, *const u8, u64, u64) -> i32 =
        unsafe { std::mem::transmute(create as usize) };
    let result = create(physical, copy.as_ptr(), 0, out);
    if tracing() || result != VK_SUCCESS {
        eprintln!("cs2metal: vkCreateDevice returned {result}");
    }
    result
}

/// Device extensions hidden from the game: `CS2METAL_VULKAN_HIDE`, a comma-separated
/// list.
fn hidden_extensions() -> &'static [CString] {
    static HIDDEN: std::sync::OnceLock<Vec<CString>> = std::sync::OnceLock::new();
    HIDDEN.get_or_init(|| {
        std::env::var("CS2METAL_VULKAN_HIDE")
            .unwrap_or_default()
            .split(',')
            .filter(|n| !n.is_empty())
            .filter_map(|n| CString::new(n.trim()).ok())
            .collect()
    })
}

/// `vkEnumerateDeviceExtensionProperties(physical, layer, count, properties)`,
/// without the hidden extensions.
extern "C" fn enumerate_device_extensions(
    physical: u64,
    layer: *const c_char,
    count: *mut u32,
    properties: *mut u8,
) -> i32 {
    const PROPERTIES: usize = 260;
    let f = loader_function(
        INSTANCE.lock().map_or(0, |i| *i),
        c"vkEnumerateDeviceExtensionProperties",
    );
    if f == 0 || count.is_null() {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    // SAFETY: the loader's vkEnumerateDeviceExtensionProperties.
    let f: extern "C" fn(u64, *const c_char, *mut u32, *mut u8) -> i32 =
        unsafe { std::mem::transmute(f as usize) };
    let hidden = hidden_extensions();
    if hidden.is_empty() {
        return f(physical, layer, count, properties);
    }
    let mut all = 0u32;
    if f(physical, layer, &mut all, std::ptr::null_mut()) != VK_SUCCESS {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    let mut buf = vec![0u8; PROPERTIES * all as usize];
    let result = f(physical, layer, &mut all, buf.as_mut_ptr());
    if result < 0 {
        return result;
    }
    let kept: Vec<&[u8]> = buf
        .chunks(PROPERTIES)
        .take(all as usize)
        .filter(|p| {
            CStr::from_bytes_until_nul(&p[..256])
                .map_or(true, |n| !hidden.iter().any(|h| h.as_c_str() == n))
        })
        .collect();
    // SAFETY: the guest passes a count, and room for that many when properties
    // is not null.
    unsafe {
        if properties.is_null() {
            *count = kept.len() as u32;
            return VK_SUCCESS;
        }
        let room = (*count as usize).min(kept.len());
        for (i, p) in kept.iter().take(room).enumerate() {
            std::ptr::copy_nonoverlapping(p.as_ptr(), properties.add(i * PROPERTIES), PROPERTIES);
        }
        *count = room as u32;
        if room < kept.len() { 5 } else { VK_SUCCESS } // VK_INCOMPLETE
    }
}

/// The loader's `vkCmdBindDescriptorSets`, recorded when the guest asks for it.
static BIND_DESCRIPTOR_SETS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// The loader's `vkCmdBlitImage`, behind [`blit_image`].
static BLIT_IMAGE: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// The swapchains the game made: each one's handle, extent, and images.
/// A swapchain's handle, extent, and images.
type Swapchain = (u64, (u32, u32), Vec<u64>);

static SWAPCHAINS: Mutex<Vec<Swapchain>> = Mutex::new(Vec::new());

/// The extent of the swapchain `image` belongs to, if it is a swapchain image.
fn swapchain_extent(image: u64) -> Option<(u32, u32)> {
    let swapchains = SWAPCHAINS.lock().ok()?;
    swapchains
        .iter()
        .find(|(_, _, images)| images.contains(&image))
        .map(|&(_, extent, _)| extent)
}

/// Bytes of a `VkImageBlit`: source offsets (two of x, y, z) at 16, the
/// destination's at 56.
const IMAGE_BLIT: usize = 80;

/// The corners of a blit's rectangle whose offsets start at `at` in `region`.
fn corners(region: &[u8; IMAGE_BLIT], at: usize) -> present::Corners {
    let word =
        |o: usize| i32::from_ne_bytes([region[o], region[o + 1], region[o + 2], region[o + 3]]);
    [word(at), word(at + 4), word(at + 12), word(at + 16)]
}

/// `vkCmdBlitImage`. A single-region blit into a swapchain image is the game
/// putting its picture on the screen: [`present::blit_filter`] may change its
/// filter, and [`present::show`] learns where it lands. Traced: each new pair
/// of rectangles with its filter, once.
extern "C" fn blit_image(
    command_buffer: u64,
    source: u64,
    source_layout: u32,
    destination: u64,
    destination_layout: u32,
    count: u32,
    regions: *const u8,
    filter: u32,
) {
    let mut copy = [0u8; IMAGE_BLIT];
    let mut filter = filter;
    if count == 1 && !regions.is_null() {
        // SAFETY: the guest passes one VkImageBlit.
        unsafe { std::ptr::copy_nonoverlapping(regions, copy.as_mut_ptr(), IMAGE_BLIT) };
        let (from, to) = (corners(&copy, 16), corners(&copy, 56));
        let extent = swapchain_extent(destination);
        let chosen = extent.and_then(|_| present::blit_filter(from, to, filter));
        if tracing() {
            trace_blit(from, to, filter, chosen);
        }
        if let Some(extent) = extent {
            present::show(to, extent);
        }
        if let Some(chosen) = chosen {
            filter = chosen;
        }
    }
    let real = BLIT_IMAGE.load(std::sync::atomic::Ordering::Acquire);
    if real == 0 {
        return;
    }
    // SAFETY: the loader's vkCmdBlitImage.
    let real = unsafe {
        std::mem::transmute::<usize, extern "C" fn(u64, u64, u32, u64, u32, u32, *const u8, u32)>(
            real as usize,
        )
    };
    real(
        command_buffer,
        source,
        source_layout,
        destination,
        destination_layout,
        count,
        regions,
        filter,
    );
}

/// The loader's `vkCmdCopyImage` and `vkCmdResolveImage`, behind
/// [`copy_image`] and [`resolve_image`].
static COPY_IMAGE: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static RESOLVE_IMAGE: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// Bytes of a `VkImageCopy` or a `VkImageResolve`, which share a layout:
/// destination offset (x, y) at 44, extent (width, height) at 56.
const IMAGE_COPY: usize = 68;

/// Where a copy or a resolve of one region lands in a swapchain image: passed
/// to [`present::show`]. Traced: each kind once.
fn note_written(destination: u64, count: u32, regions: *const u8) {
    if regions.is_null() || count == 0 {
        return;
    }
    let mut region = [0u8; IMAGE_COPY];
    // SAFETY: the guest passes at least one region of IMAGE_COPY bytes.
    unsafe { std::ptr::copy_nonoverlapping(regions, region.as_mut_ptr(), IMAGE_COPY) };
    let word =
        |o: usize| i32::from_ne_bytes([region[o], region[o + 1], region[o + 2], region[o + 3]]);
    let (x, y, w, h) = (word(44), word(48), word(56), word(60));
    let extent = swapchain_extent(destination);
    if tracing() {
        trace_copy(destination, [x, y, w, h], count);
    }
    if let (Some(extent), 1) = (extent, count) {
        present::show([x, y, x + w, y + h], extent);
    }
}

type CopyOrResolve = extern "C" fn(u64, u64, u32, u64, u32, u32, *const u8);

/// The loader's function behind `real`, if the guest asked for it.
fn forward(real: &std::sync::atomic::AtomicU64) -> Option<CopyOrResolve> {
    let real = real.load(std::sync::atomic::Ordering::Acquire);
    // SAFETY: the loader's vkCmdCopyImage or vkCmdResolveImage, stored when
    // the guest asked for it.
    (real != 0).then(|| unsafe { std::mem::transmute::<usize, CopyOrResolve>(real as usize) })
}

/// `vkCmdCopyImage`: see [`note_written`].
extern "C" fn copy_image(
    command_buffer: u64,
    source: u64,
    source_layout: u32,
    destination: u64,
    destination_layout: u32,
    count: u32,
    regions: *const u8,
) {
    note_written(destination, count, regions);
    if let Some(real) = forward(&COPY_IMAGE) {
        real(
            command_buffer,
            source,
            source_layout,
            destination,
            destination_layout,
            count,
            regions,
        );
    }
}

/// `vkCmdResolveImage`: see [`note_written`]. With multisampling on, a picture
/// as tall as the window is resolved 1:1 straight into the swapchain image
/// (issue #4), where nothing can stretch it.
extern "C" fn resolve_image(
    command_buffer: u64,
    source: u64,
    source_layout: u32,
    destination: u64,
    destination_layout: u32,
    count: u32,
    regions: *const u8,
) {
    note_written(destination, count, regions);
    if let Some(real) = forward(&RESOLVE_IMAGE) {
        real(
            command_buffer,
            source,
            source_layout,
            destination,
            destination_layout,
            count,
            regions,
        );
    }
}

/// The trace's line for a copy or a resolve, once for each kind: where it
/// lands and how large it is, and whether into a swapchain image.
fn trace_copy(destination: u64, at: [i32; 4], count: u32) {
    static SEEN: Mutex<Vec<([i32; 4], bool)>> = Mutex::new(Vec::new());
    let swapchain = swapchain_extent(destination);
    let Ok(mut seen) = SEEN.lock() else {
        return;
    };
    if seen.contains(&(at, swapchain.is_some())) || seen.len() >= 64 {
        return;
    }
    seen.push((at, swapchain.is_some()));
    eprintln!(
        "cs2metal: copy or resolve to ({},{}) {}x{} regions {count}, swapchain {swapchain:?}",
        at[0], at[1], at[2], at[3]
    );
}

type BindDescriptorSets = extern "C" fn(u64, u32, u64, u32, u32, *const u64, u32, *const u32);

/// The runs of consecutive sets that are not null, as (first index, length).
fn bound_runs(sets: &[u64]) -> Vec<(usize, usize)> {
    let mut runs: Vec<(usize, usize)> = Vec::new();
    for (i, &set) in sets.iter().enumerate() {
        if set == 0 {
            continue;
        }
        match runs.last_mut() {
            Some((start, len)) if *start + *len == i => *len += 1,
            _ => runs.push((i, 1)),
        }
    }
    runs
}

/// `vkCmdBindDescriptorSets(commandBuffer, bindPoint, layout, firstSet, count,
/// sets, dynamicOffsetCount, dynamicOffsets)`: null sets are left out.
///
/// The renderer binds ranges of sets with `VK_NULL_HANDLE` among them. The
/// Linux drivers skip those; MoltenVK reads through the null pointer when it
/// encodes the command, and the thread that submits the frame never returns.
/// So each run of sets that are not null is bound by a call of its own, which
/// leaves the numbers in between as they were, as a skipped set does.
extern "C" fn bind_descriptor_sets(
    command_buffer: u64,
    bind_point: u32,
    layout: u64,
    first: u32,
    count: u32,
    sets: *const u64,
    dynamic_count: u32,
    dynamic: *const u32,
) {
    let real = BIND_DESCRIPTOR_SETS.load(std::sync::atomic::Ordering::Acquire);
    if real == 0 {
        return;
    }
    // SAFETY: the loader's vkCmdBindDescriptorSets.
    let real = unsafe { std::mem::transmute::<usize, BindDescriptorSets>(real as usize) };
    let handles: &[u64] = if sets.is_null() || count == 0 {
        &[]
    } else {
        // SAFETY: the guest passes `count` set handles.
        unsafe { std::slice::from_raw_parts(sets, count as usize) }
    };
    if !handles.contains(&0) {
        return real(
            command_buffer,
            bind_point,
            layout,
            first,
            count,
            sets,
            dynamic_count,
            dynamic,
        );
    }
    let runs = bound_runs(handles);
    static NAMED: std::sync::Once = std::sync::Once::new();
    NAMED.call_once(|| {
        eprintln!(
            "cs2metal: vkCmdBindDescriptorSets with null sets ({} of {count} bound, from set \
             {first}, {dynamic_count} dynamic offsets); the null ones are left out",
            runs.iter().map(|r| r.1).sum::<usize>()
        );
    });
    // Dynamic offsets go to the sets that have dynamic descriptors, in order,
    // and a null set has none. Which run takes how many is in the set layouts,
    // which the bridge does not keep: one run takes them all, several are
    // named once and the first takes them.
    if runs.len() > 1 && dynamic_count > 0 {
        static SPLIT: std::sync::Once = std::sync::Once::new();
        SPLIT.call_once(|| {
            eprintln!(
                "cs2metal: vkCmdBindDescriptorSets: {dynamic_count} dynamic offsets across \
                 {} runs of sets; given to the first",
                runs.len()
            );
        });
    }
    for (i, &(start, len)) in runs.iter().enumerate() {
        let (offsets, offset_list) = if i == 0 {
            (dynamic_count, dynamic)
        } else {
            (0, std::ptr::null())
        };
        real(
            command_buffer,
            bind_point,
            layout,
            first + start as u32,
            len as u32,
            // SAFETY: inside the guest's array of `count` handles.
            unsafe { sets.add(start) },
            offsets,
            offset_list,
        );
    }
}

/// The loader's device function `name`, for the traced wrappers.
fn device_function(device: u64, name: &CStr) -> u64 {
    let gdpa = real(|s| s.get_device_proc_addr);
    if gdpa == 0 {
        return 0;
    }
    // SAFETY: the loader's vkGetDeviceProcAddr.
    let gdpa: GetProcAddr = unsafe { std::mem::transmute(gdpa) };
    gdpa(device, name.as_ptr())
}

/// The trace's line for a blit, once for each kind.
fn trace_blit(from: present::Corners, to: present::Corners, filter: u32, chosen: Option<u32>) {
    static SEEN: Mutex<Vec<(present::Corners, present::Corners, u32)>> = Mutex::new(Vec::new());
    let Ok(mut seen) = SEEN.lock() else {
        return;
    };
    if seen.contains(&(from, to, filter)) || seen.len() >= 64 {
        return;
    }
    seen.push((from, to, filter));
    let became = chosen.map_or(String::new(), |f| format!(", made filter {f}"));
    let what = if filter == u32::MAX {
        "vkCmdCopyImage".to_owned()
    } else {
        format!("vkCmdBlitImage filter {filter}")
    };
    eprintln!(
        "cs2metal: {what} ({},{})-({},{}) to ({},{})-({},{}){became}",
        from[0], from[1], from[2], from[3], to[0], to[1], to[2], to[3]
    );
}

static DEVICE: Mutex<u64> = Mutex::new(0);

/// Counts calls and results of a traced function, logging the first few and
/// every change of result.
fn count(what: &str, result: i32) {
    static SEEN: Mutex<Vec<(String, i32, u64)>> = Mutex::new(Vec::new());
    let Ok(mut seen) = SEEN.lock() else {
        return;
    };
    let entry = seen.iter_mut().find(|(w, _, _)| w == what);
    match entry {
        Some((_, last, n)) => {
            *n += 1;
            if *last != result || n.is_power_of_two() {
                eprintln!("cs2metal: {what} returned {result} (call {n})");
                *last = result;
            }
        }
        None => {
            eprintln!("cs2metal: {what} returned {result} (call 1)");
            seen.push((what.to_owned(), result, 1));
        }
    }
}

/// `vkCreateSwapchainKHR`: the swapchain is kept with its extent, for
/// [`blit_image`]. Traced: the extent, format, present mode, the structures
/// chained to the request, and the window and layer it presents into.
extern "C" fn create_swapchain(device: u64, info: u64, _allocator: u64, out: u64) -> i32 {
    if let Ok(mut d) = DEVICE.lock() {
        *d = device;
    }
    let f = device_function(device, c"vkCreateSwapchainKHR");
    if f == 0 || info == 0 {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    // VkSwapchainCreateInfoKHR: minImageCount at 32, format 36, color space 40,
    // extent 44 and 48, present mode at 88 (after the queue family fields).
    // SAFETY: the guest passes a VkSwapchainCreateInfoKHR.
    let field = |o: u64| unsafe { std::ptr::read_unaligned((info + o) as *const u32) };
    let extent = (field(44), field(48));
    if tracing() {
        eprintln!(
            "cs2metal: vkCreateSwapchainKHR images {} format {} colorspace {} extent {}x{} usage {:#x} present mode {}",
            field(32),
            field(36),
            field(40),
            extent.0,
            extent.1,
            field(56),
            field(88)
        );
        // SAFETY: the guest's chain of structures, each led by its type and next.
        for (kind, at) in unsafe { chain(field_u64(info, 8)) } {
            if kind == SWAPCHAIN_PRESENT_SCALING_CREATE_INFO {
                // SAFETY: that structure: behavior at 16, gravity x and y at 20, 24.
                let read = |o: u64| unsafe { std::ptr::read_unaligned((at + o) as *const u32) };
                eprintln!(
                    "cs2metal: vkCreateSwapchainKHR present scaling {:#x} gravity x {:#x} y {:#x}",
                    read(16),
                    read(20),
                    read(24)
                );
            } else {
                eprintln!("cs2metal: vkCreateSwapchainKHR chains structure type {kind}");
            }
        }
    }
    // SAFETY: the loader's vkCreateSwapchainKHR. The guest's allocation
    // callbacks are guest code, and stay behind, as for the other adjusted
    // calls; vkDestroySwapchainKHR leaves them behind too.
    let f: extern "C" fn(u64, u64, u64, u64) -> i32 = unsafe { std::mem::transmute(f as usize) };
    let result = f(device, info, 0, out);
    if result == VK_SUCCESS && out != 0 {
        // SAFETY: on success the loader wrote the handle there.
        let handle = unsafe { std::ptr::read_unaligned(out as *const u64) };
        if let Ok(mut swapchains) = SWAPCHAINS.lock() {
            swapchains.retain(|&(h, _, _)| h != handle);
            swapchains.push((handle, extent, Vec::new()));
        }
        present::forget();
    }
    if tracing() {
        count("vkCreateSwapchainKHR", result);
        eprintln!("cs2metal: swapchain made: {}", present::describe());
    }
    result
}

/// `vkCreateGraphicsPipelines` and `vkCreateComputePipelines`, timed: a slow
/// creation is MoltenVK having Metal compile while a frame waits, which the
/// shader cache is there to spare (docs/SHADER_CACHE_DECISION.md). The log
/// says how often and how long. Graphics pipelines Metal must compile are
/// made on a worker instead, when that is on ([`crate::async_pipelines`]).
fn create_pipelines(
    name: &CStr,
    device: u64,
    cache: u64,
    count: u32,
    infos: u64,
    pipelines: u64,
) -> i32 {
    let f = device_function(device, name);
    if f == 0 {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    let started = std::time::Instant::now();
    let graphics = name.to_bytes() == b"vkCreateGraphicsPipelines";
    let result = if graphics && crate::async_pipelines::enabled() && pipelines != 0 {
        create_deferred(device, f, cache, count, infos, pipelines)
    } else {
        // SAFETY: the loader's function of that name; both share one signature.
        // The guest's allocation callbacks are guest code, and stay behind, as
        // for the other adjusted calls; vkDestroyPipeline leaves them behind too.
        let f: extern "C" fn(u64, u64, u32, u64, u64, u64) -> i32 =
            unsafe { std::mem::transmute(f as usize) };
        f(device, cache, count, infos, 0, pipelines)
    };
    crate::pipelines::created(count, started.elapsed());
    result
}

/// Graphics pipelines one at a time through the workers: each the pipeline,
/// or a stand-in while it compiles; one whose description cannot be copied, or
/// whose draws may not be left out, is created as before. The first failure is
/// the call's result.
fn create_deferred(device: u64, f: u64, cache: u64, count: u32, infos: u64, pipelines: u64) -> i32 {
    let destroy = device_function(device, c"vkDestroyPipeline");
    // SAFETY: the loader's vkCreateGraphicsPipelines.
    let direct: extern "C" fn(u64, u64, u32, u64, u64, u64) -> i32 =
        unsafe { std::mem::transmute(f as usize) };
    let mut result = VK_SUCCESS;
    for i in 0..u64::from(count) {
        // VkGraphicsPipelineCreateInfo is 144 bytes; the handles 8.
        let info = infos + i * 144;
        let out = pipelines + i * 8;
        // SAFETY: the guest hands `count` valid descriptions.
        let made = unsafe { crate::async_pipelines::copy(info) }
            .filter(crate::async_pipelines::Owned::may_draw_late)
            .and_then(|owned| crate::async_pipelines::create(device, f, destroy, owned));
        let (status, handle) = match made {
            Some(made) => made,
            None => {
                let mut handle = 0u64;
                let status = direct(device, cache, 1, info, 0, &mut handle as *mut u64 as u64);
                (status, handle)
            }
        };
        // SAFETY: the guest's array of `count` handles.
        unsafe { std::ptr::write_unaligned(out as *mut u64, handle) };
        if status != VK_SUCCESS && result == VK_SUCCESS {
            result = status;
        }
    }
    result
}

extern "C" fn create_graphics_pipelines(
    device: u64,
    cache: u64,
    count: u32,
    infos: u64,
    _allocator: u64,
    pipelines: u64,
) -> i32 {
    create_pipelines(
        c"vkCreateGraphicsPipelines",
        device,
        cache,
        count,
        infos,
        pipelines,
    )
}

extern "C" fn create_compute_pipelines(
    device: u64,
    cache: u64,
    count: u32,
    infos: u64,
    _allocator: u64,
    pipelines: u64,
) -> i32 {
    create_pipelines(
        c"vkCreateComputePipelines",
        device,
        cache,
        count,
        infos,
        pipelines,
    )
}

/// `vkDestroyPipeline`: a stand-in's pipeline is destroyed when it is made.
extern "C" fn destroy_pipeline(device: u64, pipeline: u64, _allocator: u64) {
    let f = device_function(device, c"vkDestroyPipeline");
    if f == 0 || crate::async_pipelines::destroy(device, f, pipeline) {
        return;
    }
    // SAFETY: the loader's vkDestroyPipeline; pipelines are made without the
    // guest's allocation callbacks, so destroyed without them.
    let f: extern "C" fn(u64, u64, u64) = unsafe { std::mem::transmute(f as usize) };
    f(device, pipeline, 0);
}

/// A destruction of an object a pipeline names: it waits while a worker still
/// makes a pipeline that names it (`async_pipelines::destroy_named`).
fn destroy_named(name: &CStr, device: u64, object: u64) {
    let f = device_function(device, name);
    if f == 0 || crate::async_pipelines::destroy_named(device, f, object) {
        return;
    }
    // SAFETY: the loader's function of that name. The guest's allocation
    // callbacks are guest code and stay behind, as for vkDestroyPipeline.
    let f: extern "C" fn(u64, u64, u64) = unsafe { std::mem::transmute(f as usize) };
    f(device, object, 0);
}

extern "C" fn destroy_shader_module(device: u64, module: u64, _allocator: u64) {
    destroy_named(c"vkDestroyShaderModule", device, module);
}

extern "C" fn destroy_pipeline_layout(device: u64, layout: u64, _allocator: u64) {
    destroy_named(c"vkDestroyPipelineLayout", device, layout);
}

extern "C" fn destroy_render_pass(device: u64, pass: u64, _allocator: u64) {
    destroy_named(c"vkDestroyRenderPass", device, pass);
}

static BIND_PIPELINE: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static DRAW: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static DRAW_INDEXED: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static DRAW_INDIRECT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static DRAW_INDEXED_INDIRECT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static DRAW_INDIRECT_COUNT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static DRAW_INDEXED_INDIRECT_COUNT: std::sync::atomic::AtomicU64 =
    std::sync::atomic::AtomicU64::new(0);

/// `vkCmdBindPipeline`: a stand-in binds its pipeline once made; while it
/// compiles nothing is bound, and the command buffer's draws are left out
/// until its next bind.
extern "C" fn bind_pipeline(command_buffer: u64, bind_point: u32, pipeline: u64) {
    let real = BIND_PIPELINE.load(std::sync::atomic::Ordering::Acquire);
    match crate::async_pipelines::resolve(pipeline) {
        Some(pipeline) if real != 0 => {
            crate::async_pipelines::note_bind(command_buffer, bind_point, false);
            // SAFETY: the loader's vkCmdBindPipeline.
            let f: extern "C" fn(u64, u32, u64) = unsafe { std::mem::transmute(real as usize) };
            f(command_buffer, bind_point, pipeline);
        }
        Some(_) => {}
        None => crate::async_pipelines::note_bind(command_buffer, bind_point, true),
    }
}

/// A debug name or tag of an object: a stand-in is never handed to the driver,
/// which would take it for a pipeline of its own. The four structures these
/// calls take keep the object's type at 16 and its handle at 24, in at most
/// 56 bytes.
fn name_object(name: &CStr, device: u64, info: u64, size: usize) -> i32 {
    let f = device_function(device, name);
    if f == 0 || info == 0 {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    let mut copy = [0u64; 7];
    // SAFETY: the guest hands a structure of `size` bytes, at most 56.
    unsafe { std::ptr::copy_nonoverlapping(info as *const u8, copy.as_mut_ptr() as *mut u8, size) };
    // The type is the low half of the third word; the handle the fourth word.
    let (kind, handle) = (copy[2] as u32, copy[3]);
    let Some(handle) = crate::async_pipelines::named_object(kind, handle) else {
        // A pipeline still compiling: its name is dropped.
        return VK_SUCCESS;
    };
    copy[3] = handle;
    // SAFETY: the loader's function of that name, with the copy.
    let f: extern "C" fn(u64, u64) -> i32 = unsafe { std::mem::transmute(f as usize) };
    f(device, copy.as_ptr() as u64)
}

extern "C" fn set_debug_utils_object_name(device: u64, info: u64) -> i32 {
    name_object(c"vkSetDebugUtilsObjectNameEXT", device, info, 40)
}

extern "C" fn set_debug_utils_object_tag(device: u64, info: u64) -> i32 {
    name_object(c"vkSetDebugUtilsObjectTagEXT", device, info, 56)
}

extern "C" fn debug_marker_set_object_name(device: u64, info: u64) -> i32 {
    name_object(c"vkDebugMarkerSetObjectNameEXT", device, info, 40)
}

extern "C" fn debug_marker_set_object_tag(device: u64, info: u64) -> i32 {
    name_object(c"vkDebugMarkerSetObjectTagEXT", device, info, 56)
}

/// The draws: left out on a command buffer whose pipeline is still compiling.
macro_rules! draw_wrapper {
    ($name:ident, $real:ident, ($($arg:ident: $ty:ty),*)) => {
        extern "C" fn $name(command_buffer: u64, $($arg: $ty),*) {
            if crate::async_pipelines::skips(command_buffer) {
                return;
            }
            let real = $real.load(std::sync::atomic::Ordering::Acquire);
            if real != 0 {
                // SAFETY: the loader's function of that name and signature.
                let f: extern "C" fn(u64, $($ty),*) = unsafe { std::mem::transmute(real as usize) };
                f(command_buffer, $($arg),*);
            }
        }
    };
}
draw_wrapper!(draw, DRAW, (vertices: u32, instances: u32, first_vertex: u32, first_instance: u32));
draw_wrapper!(draw_indexed, DRAW_INDEXED, (indices: u32, instances: u32, first_index: u32, offset: i32, first_instance: u32));
draw_wrapper!(draw_indirect, DRAW_INDIRECT, (buffer: u64, offset: u64, count: u32, stride: u32));
draw_wrapper!(draw_indexed_indirect, DRAW_INDEXED_INDIRECT, (buffer: u64, offset: u64, count: u32, stride: u32));
draw_wrapper!(draw_indirect_count, DRAW_INDIRECT_COUNT, (buffer: u64, offset: u64, count_buffer: u64, count_offset: u64, max: u32, stride: u32));
draw_wrapper!(draw_indexed_indirect_count, DRAW_INDEXED_INDIRECT_COUNT, (buffer: u64, offset: u64, count_buffer: u64, count_offset: u64, max: u32, stride: u32));

/// `vkGetSwapchainImagesKHR`: the images are kept with their swapchain.
extern "C" fn get_swapchain_images(
    device: u64,
    swapchain: u64,
    count: *mut u32,
    images: *mut u64,
) -> i32 {
    let f = device_function(device, c"vkGetSwapchainImagesKHR");
    if f == 0 || count.is_null() {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    // SAFETY: the loader's vkGetSwapchainImagesKHR.
    let f: extern "C" fn(u64, u64, *mut u32, *mut u64) -> i32 =
        unsafe { std::mem::transmute(f as usize) };
    let result = f(device, swapchain, count, images);
    if result >= 0 && !images.is_null() {
        // SAFETY: the loader filled `*count` handles.
        let got = unsafe { std::slice::from_raw_parts(images, *count as usize) }.to_vec();
        if let Ok(mut swapchains) = SWAPCHAINS.lock() {
            if let Some(entry) = swapchains.iter_mut().find(|(h, _, _)| *h == swapchain) {
                entry.2 = got;
            }
        }
    }
    result
}

/// The views the game made of swapchain images: each view and its image.
static SWAPCHAIN_VIEWS: Mutex<Vec<(u64, u64)>> = Mutex::new(Vec::new());

/// The swapchain image `view` shows, if it is a view of one.
fn swapchain_view_image(view: u64) -> Option<u64> {
    let views = SWAPCHAIN_VIEWS.lock().ok()?;
    views
        .iter()
        .find(|(v, _)| *v == view)
        .map(|&(_, image)| image)
}

/// `vkCreateImageView`: a view of a swapchain image is kept, for
/// [`begin_rendering`].
extern "C" fn create_image_view(device: u64, info: u64, _allocator: u64, out: *mut u64) -> i32 {
    let f = device_function(device, c"vkCreateImageView");
    if f == 0 || info == 0 || out.is_null() {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    // SAFETY: the loader's vkCreateImageView, without the guest's allocation
    // callbacks, as for the other adjusted calls.
    let f: extern "C" fn(u64, u64, u64, *mut u64) -> i32 =
        unsafe { std::mem::transmute(f as usize) };
    let result = f(device, info, 0, out);
    if result == VK_SUCCESS {
        // SAFETY: the guest passes a whole VkImageViewCreateInfo.
        let bytes = unsafe {
            std::slice::from_raw_parts(
                info as *const u8,
                crate::image_trace::IMAGE_VIEW_CREATE_INFO,
            )
        };
        if let Some((image, kind)) = crate::image_trace::view_kind(bytes) {
            // SAFETY: on success the loader wrote the view.
            crate::image_trace::note_view_image(unsafe { std::ptr::read_unaligned(out) }, image);
            if let Some(line) = crate::image_trace::note_view(image, kind) {
                eprintln!("{line}");
            }
        }
        // SAFETY: VkImageViewCreateInfo holds its image at 24; on success the
        // loader wrote the view.
        let (image, view) = unsafe { (field_u64(info, 24), std::ptr::read_unaligned(out)) };
        if swapchain_extent(image).is_some() {
            if tracing() {
                eprintln!("cs2metal: view {view:#x} of swapchain image {image:#x}");
            }
            if let Ok(mut views) = SWAPCHAIN_VIEWS.lock() {
                views.retain(|&(v, _)| v != view);
                views.push((view, image));
            }
        }
    }
    result
}

/// `vkCreateImage`, traced: each kind of image once, with the usage MoltenVK
/// gives it that may cost Apple's lossless compression ([`crate::image_trace`]).
extern "C" fn create_image(device: u64, info: u64, _allocator: u64, out: *mut u64) -> i32 {
    let f = device_function(device, c"vkCreateImage");
    if f == 0 || info == 0 || out.is_null() {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    // SAFETY: the loader's vkCreateImage, without the guest's allocation
    // callbacks, as for the other adjusted calls.
    let f: extern "C" fn(u64, u64, u64, *mut u64) -> i32 =
        unsafe { std::mem::transmute(f as usize) };
    let result = f(device, info, 0, out);
    if result == VK_SUCCESS {
        // SAFETY: the guest passes a whole VkImageCreateInfo and its chain; a
        // VkImageFormatListCreateInfo holds its count at 16 and its formats at 24.
        let (bytes, formats, image) = unsafe {
            let bytes = std::slice::from_raw_parts(
                info as *const u8,
                crate::image_trace::IMAGE_CREATE_INFO,
            );
            let formats = chain(field_u64(info, 8))
                .into_iter()
                .find(|&(kind, _)| kind == crate::image_trace::IMAGE_FORMAT_LIST_CREATE_INFO)
                .map(|(_, at)| {
                    let count = std::ptr::read_unaligned((at + 16) as *const u32).min(64) as usize;
                    let list = field_u64(at, 24);
                    (0..count)
                        .map(|i| {
                            if list == 0 {
                                0
                            } else {
                                std::ptr::read_unaligned((list + 4 * i as u64) as *const u32)
                            }
                        })
                        .collect::<Vec<u32>>()
                });
            (bytes, formats, std::ptr::read_unaligned(out))
        };
        if let Some(kind) = crate::image_trace::image_kind(bytes, formats) {
            if let Some(line) = crate::image_trace::note_image(image, kind) {
                eprintln!("{line}");
            }
        }
    }
    result
}

/// `vkCreateDescriptorUpdateTemplate`, traced: its storage-image entries are
/// kept, to tell which images the game binds as storage.
extern "C" fn create_descriptor_update_template(
    device: u64,
    info: u64,
    _allocator: u64,
    out: *mut u64,
) -> i32 {
    let f = device_function(device, c"vkCreateDescriptorUpdateTemplate");
    if f == 0 || info == 0 || out.is_null() {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    // SAFETY: the loader's vkCreateDescriptorUpdateTemplate, without the
    // guest's allocation callbacks.
    let f: extern "C" fn(u64, u64, u64, *mut u64) -> i32 =
        unsafe { std::mem::transmute(f as usize) };
    let result = f(device, info, 0, out);
    if result == VK_SUCCESS {
        // SAFETY: VkDescriptorUpdateTemplateCreateInfo holds its entry count at
        // 20 and its entries at 24; on success the loader wrote the template.
        let (entries, template) = unsafe {
            let count = std::ptr::read_unaligned((info + 20) as *const u32).min(4096) as usize;
            let at = field_u64(info, 24);
            let bytes = if at == 0 {
                &[][..]
            } else {
                std::slice::from_raw_parts(
                    at as *const u8,
                    count * crate::image_trace::TEMPLATE_ENTRY,
                )
            };
            (
                crate::image_trace::storage_entries(bytes),
                std::ptr::read_unaligned(out),
            )
        };
        if !entries.is_empty() {
            crate::image_trace::note_template(template, entries);
        }
    }
    result
}

/// `vkUpdateDescriptorSetWithTemplate`, traced: the images it binds as
/// storage images, each kind once.
extern "C" fn update_descriptor_set_with_template(device: u64, set: u64, template: u64, data: u64) {
    if data != 0 {
        for entry in crate::image_trace::template_storage(template) {
            for i in 0..u64::from(entry.count.min(256)) {
                // SAFETY: the template says a VkDescriptorImageInfo sits there;
                // its image view is at 8.
                let view = unsafe { field_u64(data + entry.offset + i * entry.stride, 8) };
                if let Some(line) = crate::image_trace::note_storage_view(view) {
                    eprintln!("{line}");
                }
            }
        }
    }
    let f = device_function(device, c"vkUpdateDescriptorSetWithTemplate");
    if f == 0 {
        return;
    }
    // SAFETY: the loader's vkUpdateDescriptorSetWithTemplate.
    let f: extern "C" fn(u64, u64, u64, u64) = unsafe { std::mem::transmute(f as usize) };
    f(device, set, template, data);
}

/// `vkDestroyImage`, traced: the image is forgotten first.
extern "C" fn destroy_image(device: u64, image: u64, _allocator: u64) {
    crate::image_trace::forget_image(image);
    let f = device_function(device, c"vkDestroyImage");
    if f == 0 {
        return;
    }
    // SAFETY: the loader's vkDestroyImage, without the guest's allocation
    // callbacks, as the image was made.
    let f: extern "C" fn(u64, u64, u64) = unsafe { std::mem::transmute(f as usize) };
    f(device, image, 0);
}

/// `vkDestroyImageView`: a swapchain image's view is forgotten first.
extern "C" fn destroy_image_view(device: u64, view: u64, _allocator: u64) {
    if let Ok(mut views) = SWAPCHAIN_VIEWS.lock() {
        views.retain(|&(v, _)| v != view);
    }
    let f = device_function(device, c"vkDestroyImageView");
    if f == 0 {
        return;
    }
    // SAFETY: the loader's vkDestroyImageView, without the guest's allocation
    // callbacks, as the view was made.
    let f: extern "C" fn(u64, u64, u64) = unsafe { std::mem::transmute(f as usize) };
    f(device, view, 0);
}

/// The loader's `vkCmdBeginRendering` and `vkCmdBeginRenderingKHR`.
static BEGIN_RENDERING: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static BEGIN_RENDERING_KHR: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// The swapchain image a `VkRenderingInfo` draws into, with its render area
/// (`x, y, width, height`), if it draws into one.
///
/// # Safety
/// `info` is a `VkRenderingInfo`: render area at 20, color attachment count at
/// 44, the attachments at 48, each 72 bytes with its view at 16.
unsafe fn rendering_target(info: u64) -> Option<(u64, [i32; 4])> {
    if info == 0 {
        return None;
    }
    // SAFETY: as the caller vouches.
    let word = |o: u64| unsafe { std::ptr::read_unaligned((info + o) as *const i32) };
    // SAFETY: as the caller vouches.
    let (count, attachments) = (word(44) as u32, unsafe { field_u64(info, 48) });
    if attachments == 0 {
        return None;
    }
    (0..u64::from(count.min(8)))
        // SAFETY: each attachment's view, at 16 in its 72 bytes.
        .map(|i| unsafe { field_u64(attachments + 72 * i, 16) })
        .find_map(swapchain_view_image)
        .map(|image| (image, [word(20), word(24), word(28), word(32)]))
}

fn begin_rendering_with(real: &std::sync::atomic::AtomicU64, command_buffer: u64, info: u64) {
    // SAFETY: the guest passes a VkRenderingInfo.
    if let Some((image, area)) = unsafe { rendering_target(info) } {
        if tracing() {
            trace_rendering(image, area);
        }
    }
    let real = real.load(std::sync::atomic::Ordering::Acquire);
    if real == 0 {
        return;
    }
    // SAFETY: the loader's vkCmdBeginRendering(KHR).
    let real: extern "C" fn(u64, u64) = unsafe { std::mem::transmute(real as usize) };
    real(command_buffer, info);
}

/// `vkCmdBeginRendering`: see [`rendering_target`].
extern "C" fn begin_rendering(command_buffer: u64, info: u64) {
    begin_rendering_with(&BEGIN_RENDERING, command_buffer, info);
}

/// `vkCmdBeginRenderingKHR`: see [`rendering_target`].
extern "C" fn begin_rendering_khr(command_buffer: u64, info: u64) {
    begin_rendering_with(&BEGIN_RENDERING_KHR, command_buffer, info);
}

/// The trace's line for a rendering into a swapchain image, once for each area.
fn trace_rendering(image: u64, area: [i32; 4]) {
    static SEEN: Mutex<Vec<[i32; 4]>> = Mutex::new(Vec::new());
    let Ok(mut seen) = SEEN.lock() else {
        return;
    };
    if seen.contains(&area) || seen.len() >= 32 {
        return;
    }
    seen.push(area);
    eprintln!(
        "cs2metal: rendering into swapchain image {image:#x}: area ({},{}) {}x{}, image {:?}",
        area[0],
        area[1],
        area[2],
        area[3],
        swapchain_extent(image)
    );
}

/// `vkDestroySwapchainKHR`: its images are forgotten before the loader frees
/// them, so that a later image at the same address is not taken for one.
extern "C" fn destroy_swapchain(device: u64, swapchain: u64, _allocator: u64) {
    if let Ok(mut swapchains) = SWAPCHAINS.lock() {
        swapchains.retain(|&(h, _, _)| h != swapchain);
    }
    let f = device_function(device, c"vkDestroySwapchainKHR");
    if f == 0 {
        return;
    }
    // SAFETY: the loader's vkDestroySwapchainKHR, without the guest's
    // allocation callbacks, as the swapchain was made.
    let f: extern "C" fn(u64, u64, u64) = unsafe { std::mem::transmute(f as usize) };
    f(device, swapchain, 0);
}

/// `VK_STRUCTURE_TYPE_SWAPCHAIN_PRESENT_SCALING_CREATE_INFO_EXT`.
const SWAPCHAIN_PRESENT_SCALING_CREATE_INFO: u32 = 1_000_275_004;

/// The word at `base + offset`.
///
/// # Safety
/// The caller vouches that eight bytes are readable there.
unsafe fn field_u64(base: u64, offset: u64) -> u64 {
    // SAFETY: as the caller vouches.
    unsafe { std::ptr::read_unaligned((base + offset) as *const u64) }
}

/// The type and address of each structure in a Vulkan `pNext` chain, at most
/// sixteen.
///
/// # Safety
/// `next` is null or the first of a chain of Vulkan structures.
unsafe fn chain(mut next: u64) -> Vec<(u32, u64)> {
    let mut found = Vec::new();
    while next != 0 && found.len() < 16 {
        // SAFETY: each structure starts with its type, then the next pointer.
        let kind = unsafe { std::ptr::read_unaligned(next as *const u32) };
        found.push((kind, next));
        // SAFETY: as above.
        next = unsafe { field_u64(next, 8) };
    }
    found
}

/// `vkAcquireNextImageKHR`, traced.
extern "C" fn acquire_next_image(
    device: u64,
    swapchain: u64,
    timeout: u64,
    semaphore: u64,
    fence: u64,
    index: u64,
) -> i32 {
    let f = device_function(device, c"vkAcquireNextImageKHR");
    if f == 0 {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    // SAFETY: the loader's vkAcquireNextImageKHR.
    let f: extern "C" fn(u64, u64, u64, u64, u64, u64) -> i32 =
        unsafe { std::mem::transmute(f as usize) };
    let result = f(device, swapchain, timeout, semaphore, fence, index);
    count("vkAcquireNextImageKHR", result);
    result
}

/// How often the trace reports the pacing of presents.
const PACING_PERIOD: std::time::Duration = std::time::Duration::from_secs(10);

/// An interval between presents long enough to be named on its own.
const LONG_PRESENT: std::time::Duration = std::time::Duration::from_millis(250);

/// The intervals between presents since the last report, in microseconds.
struct Pacing {
    last: Option<std::time::Instant>,
    since: Option<std::time::Instant>,
    intervals: Vec<u32>,
}

static PACING: Mutex<Pacing> = Mutex::new(Pacing {
    last: None,
    since: None,
    intervals: Vec::new(),
});

/// The report's line for a period's intervals between presents: how many, the
/// median, the 99th percentile, the longest, and how many took more than twice
/// the median, which is what a stutter is.
fn pacing_line(intervals: &mut [u32]) -> Option<String> {
    if intervals.is_empty() {
        return None;
    }
    intervals.sort_unstable();
    let at = |per_mille: usize| intervals[(intervals.len() - 1) * per_mille / 1000];
    let median = at(500);
    let slow = intervals.iter().filter(|&&i| i > 2 * median).count();
    let ms = |micros: u32| f64::from(micros) / 1000.0;
    Some(format!(
        "cs2metal: presents: {} in the period, median {:.1} ms, 99th percentile {:.1} ms, \
         longest {:.1} ms, {slow} over twice the median",
        intervals.len(),
        ms(median),
        ms(at(990)),
        ms(at(1000)),
    ))
}

/// Records a present for the pacing reports.
fn note_present() {
    let now = std::time::Instant::now();
    let Ok(mut pacing) = PACING.lock() else {
        return;
    };
    if let Some(last) = pacing.last {
        let micros = now.duration_since(last).as_micros();
        pacing
            .intervals
            .push(u32::try_from(micros).unwrap_or(u32::MAX));
        if micros >= LONG_PRESENT.as_micros() {
            // The time of day, to set beside the game's own console log.
            let clock = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_or(0, |d| d.as_millis());
            eprintln!(
                "cs2metal: present {} ms after the one before, at {}.{:03} (Unix time)",
                micros / 1000,
                clock / 1000,
                clock % 1000
            );
        }
    }
    pacing.last = Some(now);
    let since = *pacing.since.get_or_insert(now);
    if now.duration_since(since) >= PACING_PERIOD {
        pacing.since = Some(now);
        let mut intervals = std::mem::take(&mut pacing.intervals);
        if let Some(line) = pacing_line(&mut intervals) {
            eprintln!("{line}");
        }
        if let Some(line) = calls_line(&mut take_calls(), intervals.len()) {
            eprintln!("{line}");
        }
        let streams = crate::record::live();
        if let Some(line) = recorded_line(crate::record::take_counts(), streams, intervals.len()) {
            eprintln!("{line}");
        }
    }
}

static QUEUE_PRESENT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// `vkQueuePresentKHR`: a frame ends here for the pipelines created in it,
/// which share one wait for their workers (`async_pipelines::Frame`).
extern "C" fn present(queue: u64, info: u64) -> i32 {
    crate::async_pipelines::presented();
    let real = QUEUE_PRESENT.load(std::sync::atomic::Ordering::Acquire);
    if real == 0 {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    // SAFETY: the loader's vkQueuePresentKHR.
    let f: extern "C" fn(u64, u64) -> i32 = unsafe { std::mem::transmute(real as usize) };
    f(queue, info)
}

/// `vkQueuePresentKHR`, traced.
extern "C" fn queue_present(queue: u64, info: u64) -> i32 {
    note_present();
    crate::async_pipelines::presented();
    let device = DEVICE.lock().map_or(0, |d| *d);
    let f = device_function(device, c"vkQueuePresentKHR");
    if f == 0 {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    // SAFETY: the loader's vkQueuePresentKHR.
    let f: extern "C" fn(u64, u64) -> i32 = unsafe { std::mem::transmute(f as usize) };
    let result = f(queue, info);
    count("vkQueuePresentKHR", result);
    result
}

/// The loader's functions behind the generic traced wrappers, by name.
static TRACED: Mutex<Vec<(&'static str, u64)>> = Mutex::new(Vec::new());

fn traced_real(name: &str) -> u64 {
    TRACED
        .lock()
        .ok()
        .and_then(|t| t.iter().find(|(n, _)| *n == name).map(|(_, f)| *f))
        .unwrap_or(0)
}

/// A wrapper that calls the loader's function `$name` with up to six integer
/// arguments and counts its results.
macro_rules! traced {
    ($wrapper:ident, $name:literal) => {
        extern "C" fn $wrapper(a: u64, b: u64, c: u64, d: u64, e: u64, f: u64) -> i32 {
            let real = traced_real($name);
            if real == 0 {
                return VK_ERROR_INITIALIZATION_FAILED;
            }
            type Six = extern "C" fn(u64, u64, u64, u64, u64, u64) -> i32;
            // SAFETY: the loader's function of that name, which takes at most six
            // integer arguments; extra ones are ignored by the ABI.
            let real = unsafe { std::mem::transmute::<usize, Six>(real as usize) };
            let result = real(a, b, c, d, e, f);
            count($name, result);
            result
        }
    };
}

traced!(traced_queue_submit, "vkQueueSubmit");
traced!(traced_queue_submit2, "vkQueueSubmit2");
traced!(traced_queue_submit2_khr, "vkQueueSubmit2KHR");
traced!(traced_wait_for_fences, "vkWaitForFences");
traced!(traced_get_fence_status, "vkGetFenceStatus");
traced!(traced_wait_semaphores, "vkWaitSemaphores");
traced!(traced_wait_semaphores_khr, "vkWaitSemaphoresKHR");
traced!(traced_semaphore_value, "vkGetSemaphoreCounterValue");
traced!(traced_semaphore_value_khr, "vkGetSemaphoreCounterValueKHR");
traced!(traced_device_wait_idle, "vkDeviceWaitIdle");
traced!(traced_queue_wait_idle, "vkQueueWaitIdle");
traced!(traced_wait_for_present, "vkWaitForPresentKHR");

/// The generic traced wrapper for `name`, recording the loader's function.
fn traced_wrapper(name: &[u8], host: u64) -> Option<u64> {
    let (key, f): (&'static str, *const ()) = match name {
        b"vkQueueSubmit" => ("vkQueueSubmit", traced_queue_submit as *const ()),
        b"vkQueueSubmit2" => ("vkQueueSubmit2", traced_queue_submit2 as *const ()),
        b"vkQueueSubmit2KHR" => ("vkQueueSubmit2KHR", traced_queue_submit2_khr as *const ()),
        b"vkWaitForFences" => ("vkWaitForFences", traced_wait_for_fences as *const ()),
        b"vkGetFenceStatus" => ("vkGetFenceStatus", traced_get_fence_status as *const ()),
        b"vkWaitSemaphores" => ("vkWaitSemaphores", traced_wait_semaphores as *const ()),
        b"vkWaitSemaphoresKHR" => (
            "vkWaitSemaphoresKHR",
            traced_wait_semaphores_khr as *const (),
        ),
        b"vkGetSemaphoreCounterValue" => (
            "vkGetSemaphoreCounterValue",
            traced_semaphore_value as *const (),
        ),
        b"vkGetSemaphoreCounterValueKHR" => (
            "vkGetSemaphoreCounterValueKHR",
            traced_semaphore_value_khr as *const (),
        ),
        b"vkDeviceWaitIdle" => ("vkDeviceWaitIdle", traced_device_wait_idle as *const ()),
        b"vkQueueWaitIdle" => ("vkQueueWaitIdle", traced_queue_wait_idle as *const ()),
        b"vkWaitForPresentKHR" => ("vkWaitForPresentKHR", traced_wait_for_present as *const ()),
        _ => return None,
    };
    if let Ok(mut traced) = TRACED.lock() {
        if !traced.iter().any(|(n, _)| *n == key) {
            traced.push((key, host));
        }
    }
    Some(f as u64)
}

/// The instance the game created, for instance-level lookups the bridge makes.
static INSTANCE: Mutex<u64> = Mutex::new(0);

/// `vkCreateDebugUtilsMessengerEXT(instance, info, allocator, messenger)`.
extern "C" fn create_debug_utils_messenger(instance: u64, info: u64, _a: u64, out: u64) -> i32 {
    debug_create(instance, info, out, c"vkCreateDebugUtilsMessengerEXT")
}

/// `vkCreateDebugReportCallbackEXT(instance, info, allocator, callback)`.
extern "C" fn create_debug_report_callback(instance: u64, info: u64, _a: u64, out: u64) -> i32 {
    debug_create(instance, info, out, c"vkCreateDebugReportCallbackEXT")
}

fn debug_create(instance: u64, info: u64, out: u64, name: &CStr) -> i32 {
    let create = loader_function(instance, name);
    if create == 0 || info == 0 {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    // The create info itself heads the chain the wrapper walks.
    // SAFETY: a debug create info from the guest.
    let saved = unsafe { wrap_debug_callbacks(info) };
    // SAFETY: the loader's creation function of that name.
    let create: extern "C" fn(u64, u64, u64, u64) -> i32 =
        unsafe { std::mem::transmute(create as usize) };
    let result = create(instance, info, 0, out);
    // SAFETY: the structure wrapped above.
    unsafe { restore(saved) };
    result
}

/// Records instances as the guest creates them, through the instance wrapper's
/// output.
fn remember_instance(out: u64) {
    if out != 0 {
        // SAFETY: vkCreateInstance wrote the handle.
        let instance = unsafe { std::ptr::read_unaligned(out as *const u64) };
        if let Ok(mut i) = INSTANCE.lock() {
            *i = instance;
        }
    }
}

/// The private system call: fills the shim's `table` of `count` entries for the
/// NUL-terminated names at `names`.
pub(crate) fn bind(table: u64, names: u64, count: u64) -> i64 {
    crate::sdl::prepare_vulkan_environment();
    let Some(path) = crate::sdl::vulkan_loader().and_then(|p| CString::new(p).ok()) else {
        eprintln!("cs2metal: no Vulkan loader for macOS found; set CS2METAL_VULKAN_LOADER");
        return crate::translate::ENOENT;
    };
    // SAFETY: dlopen of the Vulkan loader, in the host domain.
    let library = unsafe { libc::dlopen(path.as_ptr(), libc::RTLD_NOW | libc::RTLD_LOCAL) };
    if library.is_null() {
        eprintln!("cs2metal: the macOS Vulkan loader did not load from {path:?}");
        return crate::translate::ENOENT;
    }
    // SAFETY: dlsym on the handle just opened.
    let (gipa, gdpa) = unsafe {
        (
            libc::dlsym(library, c"vkGetInstanceProcAddr".as_ptr()) as usize,
            libc::dlsym(library, c"vkGetDeviceProcAddr".as_ptr()) as usize,
        )
    };
    if gipa == 0 {
        return crate::translate::ENOENT;
    }
    let Ok(bridge) = Bridge::new() else {
        return crate::translate::ENOMEM;
    };
    if let Ok(mut state) = STATE.lock() {
        *state = Some(State {
            bridge,
            get_instance_proc_addr: gipa,
            get_device_proc_addr: gdpa,
        });
    }
    if crate::record::enabled() {
        // Guest code flushes a command buffer's stream through this entry.
        crate::record::start(
            host_entry(crate::record::flush_host as *const () as u64),
            counting(),
        );
    }
    for i in 0..count {
        // SAFETY: the shim passes `count` string pointers and a table as long.
        let name = unsafe { CStr::from_ptr(*((names + 8 * i) as *const *const c_char)) };
        let entry = guest_function(name, loader_function(0, name));
        // SAFETY: the shim's table has `count` entries.
        unsafe { std::ptr::write((table + 8 * i) as *mut u64, entry) };
    }
    eprintln!(
        "cs2metal: Vulkan bridge bound to {}",
        path.to_string_lossy()
    );
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_full_tracing_counts_calls_and_results() {
        assert!(!counting_value(None));
        assert!(!counting_value(Some(std::ffi::OsStr::new("pacing"))));
        assert!(counting_value(Some(std::ffi::OsStr::new("1"))));
    }

    #[test]
    fn a_pacing_report_names_the_stutters() {
        assert!(pacing_line(&mut []).is_none());
        // 98 presents at 10 ms, one at 25 ms, one at 300 ms.
        let mut intervals = vec![10_000u32; 98];
        intervals.extend([300_000, 25_000]);
        assert_eq!(
            pacing_line(&mut intervals).expect("line"),
            "cs2metal: presents: 100 in the period, median 10.0 ms, 99th percentile 25.0 ms, \
             longest 300.0 ms, 2 over twice the median"
        );
    }

    #[test]
    fn a_report_of_calls_names_the_most_called_first() {
        assert!(calls_line(&mut Vec::new(), 10).is_none());
        let mut counts = vec![
            ("vkCmdBindPipeline".to_owned(), 250),
            ("vkQueueSubmit".to_owned(), 0),
            ("vkCmdDraw".to_owned(), 1000),
            ("vkQueuePresentKHR".to_owned(), 100),
        ];
        assert_eq!(
            calls_line(&mut counts, 100).expect("line"),
            "cs2metal: vulkan calls a present: 14 in all, of 3 functions: vkCmdDraw 10.0, \
             vkCmdBindPipeline 2.5, vkQueuePresentKHR 1.0"
        );
        assert!(calls_line(&mut counts, 0).is_none());
    }

    #[test]
    fn a_report_of_recording_says_what_crossed() {
        assert!(recorded_line((0, 0, 0), 4, 100).is_none());
        assert!(recorded_line((10, 1, 0), 4, 0).is_none());
        assert_eq!(
            recorded_line((520_000, 1800, 150), 37, 100).expect("line"),
            "cs2metal: vulkan commands a present: 5200 recorded without a crossing, replayed in \
             18.0 flushes; 1.5 not recordable as they were; 37 command buffers have a stream"
        );
    }

    #[test]
    fn null_descriptor_sets_split_a_binding_into_runs() {
        assert_eq!(bound_runs(&[1, 2, 3]), [(0, 3)]);
        assert_eq!(bound_runs(&[0, 2, 3, 0, 5, 0]), [(1, 2), (4, 1)]);
        assert_eq!(bound_runs(&[0, 0]), []);
        assert_eq!(bound_runs(&[]), []);
    }

    #[test]
    fn the_shim_answers_for_the_loader_names() {
        if let Ok(mut shim) = SHIM.lock() {
            *shim = Some(CString::new("/shims/libvulkan.so.1").expect("path"));
        }
        let at = |p: &str| redirect(&CString::new(p).expect("path"));
        assert!(at("libvulkan.so.1").is_some());
        assert!(at("/runtime/lib/x86_64-linux-gnu/libvulkan.so.1").is_some());
        assert!(at("/runtime/lib/x86_64-linux-gnu/libvulkan.so.1.4.309").is_none());
        assert!(at("/game/bin/librendersystemvulkan.so").is_none());
    }

    /// Creates an instance and a device through the wrappers, on the owner's
    /// macOS loader and MoltenVK, as the renderer would. Skipped without a Vulkan
    /// SDK.
    #[cfg(target_arch = "x86_64")]
    #[test]
    fn an_instance_and_a_device_come_up_on_moltenvk() {
        let Some(loader) = crate::sdl::vulkan_loader().filter(|l| std::path::Path::new(l).exists())
        else {
            eprintln!("no Vulkan SDK; skipped");
            return;
        };
        let names: Vec<CString> = ["vkGetInstanceProcAddr", "vkCreateInstance"]
            .iter()
            .map(|n| CString::new(*n).expect("name"))
            .collect();
        let pointers: Vec<*const c_char> = names.iter().map(|n| n.as_ptr()).collect();
        let mut table = [0u64; 2];
        assert_eq!(
            bind(table.as_mut_ptr() as u64, pointers.as_ptr() as u64, 2),
            0,
            "{loader}"
        );
        assert!(table.iter().all(|&e| e != 0), "both entries bound");

        // VkInstanceCreateInfo with no extensions: sType 1, the rest zero.
        let mut info = [0u8; 64];
        info[0] = 1;
        let mut instance = 0u64;
        assert_eq!(
            create_instance(
                info.as_ptr() as u64,
                0,
                std::ptr::from_mut(&mut instance) as u64
            ),
            VK_SUCCESS,
            "portability enumeration lets the loader offer MoltenVK"
        );
        let enumerate = loader_function(instance, c"vkEnumeratePhysicalDevices");
        // SAFETY: the loader's vkEnumeratePhysicalDevices.
        let enumerate: extern "C" fn(u64, *mut u32, *mut u64) -> i32 =
            unsafe { std::mem::transmute(enumerate as usize) };
        let mut count = 1u32;
        let mut physical = 0u64;
        assert!(enumerate(instance, &mut count, &mut physical) >= 0);
        assert_eq!(count, 1, "a device");

        // One queue of family 0, priority 1.0.
        let priority = 1.0f32;
        let mut queue = [0u8; 40];
        queue[0..4].copy_from_slice(&2u32.to_le_bytes()); // VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO
        queue[24..28].copy_from_slice(&1u32.to_le_bytes());
        queue[32..40].copy_from_slice(&(std::ptr::from_ref(&priority) as u64).to_le_bytes());
        let mut device_info = [0u8; 72];
        device_info[0..4].copy_from_slice(&3u32.to_le_bytes()); // VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO
        device_info[20..24].copy_from_slice(&1u32.to_le_bytes());
        device_info[24..32].copy_from_slice(&(queue.as_ptr() as u64).to_le_bytes());
        let mut device = 0u64;
        assert_eq!(
            create_device(
                physical,
                device_info.as_ptr() as u64,
                0,
                std::ptr::from_mut(&mut device) as u64
            ),
            VK_SUCCESS,
            "with VK_KHR_portability_subset added"
        );
        assert_ne!(device, 0);
    }

    #[test]
    fn adjusted_functions_have_wrappers() {
        for name in [
            "vkGetInstanceProcAddr",
            "vkGetDeviceProcAddr",
            "vkCreateInstance",
            "vkCreateDevice",
            "vkCreateDebugUtilsMessengerEXT",
        ] {
            assert!(wrapper(name.as_bytes()).is_some(), "{name}");
        }
        assert!(wrapper(b"vkQueueSubmit").is_none());
        if crate::async_pipelines::enabled() {
            // What a deferred pipeline names may not vanish under its worker.
            for name in [
                "vkDestroyPipeline",
                "vkDestroyShaderModule",
                "vkDestroyPipelineLayout",
                "vkDestroyRenderPass",
            ] {
                assert!(wrapper(name.as_bytes()).is_some(), "{name}");
            }
            // A frame's pipelines share one wait, and the frame ends at its
            // present.
            assert!(wrapper(b"vkQueuePresentKHR").is_some());
        }
    }

    #[test]
    fn a_present_goes_on_to_the_loader() {
        extern "C" fn loader(queue: u64, info: u64) -> i32 {
            (queue + info) as i32
        }
        use std::sync::atomic::Ordering;
        // Before the game has asked for the function there is none to call.
        assert_eq!(present(40, 2), VK_ERROR_INITIALIZATION_FAILED);
        QUEUE_PRESENT.store(loader as *const () as usize as u64, Ordering::Release);
        assert_eq!(present(40, 2), 42);
        QUEUE_PRESENT.store(0, Ordering::Release);
    }
}
