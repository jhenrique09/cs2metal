//! How the game's picture reaches the screen (docs/VULKAN_BRIDGE.md): its blit
//! into the swapchain image, and, for the trace, the Core Animation layer
//! MoltenVK presents into, in the game's window.

use std::ffi::{CStr, c_char, c_void};

use crate::sdl;

#[link(name = "objc")]
unsafe extern "C" {
    fn objc_getClass(name: *const c_char) -> *mut c_void;
    fn sel_registerName(name: *const c_char) -> *mut c_void;
    fn objc_msgSend();
}

type Id = *mut c_void;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct Size {
    width: f64,
    height: f64,
}

fn selector(name: &CStr) -> Id {
    // SAFETY: sel_registerName takes any NUL-terminated name.
    unsafe { sel_registerName(name.as_ptr()) }
}

/// `[receiver name]` for a message that takes nothing and returns an object.
fn object(receiver: Id, name: &CStr) -> Id {
    if receiver.is_null() {
        return std::ptr::null_mut();
    }
    // SAFETY: every message sent through here takes no argument and returns an
    // object, as AppKit and Core Animation declare them.
    let send = unsafe {
        std::mem::transmute::<*const (), extern "C" fn(Id, Id) -> Id>(objc_msgSend as *const ())
    };
    send(receiver, selector(name))
}

/// The text of an `NSString`.
fn text(string: Id) -> String {
    if string.is_null() {
        return String::new();
    }
    // SAFETY: UTF8String takes nothing and returns a C string the object owns.
    let send = unsafe {
        std::mem::transmute::<*const (), extern "C" fn(Id, Id) -> *const c_char>(
            objc_msgSend as *const (),
        )
    };
    let p = send(string, selector(c"UTF8String"));
    if p.is_null() {
        return String::new();
    }
    // SAFETY: a NUL-terminated string, alive while the object is.
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

/// Whether `object` is a `CAMetalLayer` or one of its subclasses.
fn is_metal_layer(object: Id) -> bool {
    // SAFETY: a lookup by name.
    let class = unsafe { objc_getClass(c"CAMetalLayer".as_ptr()) };
    if object.is_null() || class.is_null() {
        return false;
    }
    // SAFETY: isKindOfClass: takes a class and returns a BOOL, one byte on both
    // of the host's architectures.
    let send = unsafe {
        std::mem::transmute::<*const (), extern "C" fn(Id, Id, Id) -> u8>(objc_msgSend as *const ())
    };
    send(object, selector(c"isKindOfClass:"), class) != 0
}

/// The Metal layer in the game's window: the layer of the content view, or of
/// one of its subviews, where SDL puts the view it makes for Vulkan.
fn metal_layer() -> Id {
    let window = sdl::game_window();
    let (properties, pointer) = (
        sdl::host_function("SDL_GetWindowProperties"),
        sdl::host_function("SDL_GetPointerProperty"),
    );
    if window == 0 || properties == 0 || pointer == 0 {
        return std::ptr::null_mut();
    }
    // SAFETY: the host library's functions of these names.
    let (properties, pointer) = unsafe {
        (
            std::mem::transmute::<usize, extern "C" fn(u64) -> u32>(properties),
            std::mem::transmute::<usize, extern "C" fn(u32, *const c_char, Id) -> Id>(pointer),
        )
    };
    let ns_window = pointer(
        properties(window),
        c"SDL.window.cocoa.window".as_ptr(),
        std::ptr::null_mut(),
    );
    let content = object(ns_window, c"contentView");
    let own = object(content, c"layer");
    if is_metal_layer(own) {
        return own;
    }
    let subviews = object(content, c"subviews");
    if subviews.is_null() {
        return std::ptr::null_mut();
    }
    // SAFETY: count takes nothing and returns an unsigned word;
    // objectAtIndex: takes one and returns an object.
    let (count, at) = unsafe {
        (
            std::mem::transmute::<*const (), extern "C" fn(Id, Id) -> usize>(
                objc_msgSend as *const (),
            ),
            std::mem::transmute::<*const (), extern "C" fn(Id, Id, usize) -> Id>(
                objc_msgSend as *const (),
            ),
        )
    };
    (0..count(subviews, selector(c"count")))
        .map(|i| object(at(subviews, selector(c"objectAtIndex:"), i), c"layer"))
        .find(|&layer| is_metal_layer(layer))
        .unwrap_or(std::ptr::null_mut())
}

/// A window size from a host SDL function that takes the window and two
/// integers to fill.
fn window_size(name: &str) -> (i32, i32) {
    let (window, f) = (sdl::game_window(), sdl::host_function(name));
    if window == 0 || f == 0 {
        return (0, 0);
    }
    // SAFETY: the host library's function of that name.
    let f =
        unsafe { std::mem::transmute::<usize, extern "C" fn(u64, *mut i32, *mut i32) -> bool>(f) };
    let (mut width, mut height) = (0, 0);
    if f(window, &mut width, &mut height) {
        (width, height)
    } else {
        (0, 0)
    }
}

/// `VK_FILTER_NEAREST` and `VK_FILTER_LINEAR`.
pub(crate) const FILTER_NEAREST: u32 = 0;
pub(crate) const FILTER_LINEAR: u32 = 1;

/// A rectangle of a blit, as two corners: `x0, y0, x1, y1`.
pub(crate) type Corners = [i32; 4];

/// The filter for the game's blit of its picture, from `source` to
/// `destination` in a swapchain image, if it should change.
///
/// The game renders at the resolution its settings name and, when that is
/// smaller than its full screen window, blits it over the swapchain image with
/// the nearest filter. That keeps a picture sharp when each of its pixels
/// becomes a whole square of the screen's, the same number across and down. At
/// any other ratio it repeats some rows and columns and not others, which
/// thickens and thins the strokes of text unevenly (issue #5: 1920x1080 over a
/// 2560x1440 image repeats one row and one column in four). There the blit
/// takes the linear filter, as a monitor's own scaler does. A 1:1 blit keeps
/// its filter.
///
/// `None` leaves the blit as it is.
pub(crate) fn blit_filter(source: Corners, destination: Corners, filter: u32) -> Option<u32> {
    let size = |c: Corners| ((c[2] - c[0]).unsigned_abs(), (c[3] - c[1]).unsigned_abs());
    let (from, to) = (size(source), size(destination));
    let chosen = if from == to {
        filter
    } else if whole_and_even(from, to) {
        FILTER_NEAREST
    } else {
        FILTER_LINEAR
    };
    (chosen != filter).then_some(chosen)
}

/// The part of a swapchain image of `extent` the window shows, as the unit
/// rectangle `x, y, width, height` a layer's `contentsRect` takes, for a
/// picture the game wrote at `destination`.
///
/// A picture anchored at the top-left corner, as tall as the image and less
/// wide, is the game's 4:3 (or 16:10, or 16:9 on an ultrawide display) left
/// in the corner (issue #4): the window shows that part alone, stretched over
/// it. A picture over the whole image shows the whole image. Anything else
/// leaves the layer as it is (`None`); a picture less tall than the image, which
/// the game blits stretched rather than writes 1:1, is not seen.
pub(crate) fn visible_part(destination: Corners, extent: (u32, u32)) -> Option<[f64; 4]> {
    let (width, height) = (i32::try_from(extent.0).ok()?, i32::try_from(extent.1).ok()?);
    match destination {
        [0, 0, w, h] if w == width && h == height => Some([0.0, 0.0, 1.0, 1.0]),
        [0, 0, w, h] if w > 0 && w < width && h == height => {
            Some([0.0, 0.0, f64::from(w) / f64::from(width), 1.0])
        }
        _ => None,
    }
}

/// The filter Core Animation fits a picture of `from` pixels to a window of
/// `to` pixels with: nearest at the same whole ratio across and down, else
/// linear (see [`blit_filter`]).
pub(crate) fn layer_filter(from: (u32, u32), to: (u32, u32)) -> u32 {
    if whole_and_even(from, to) {
        FILTER_NEAREST
    } else {
        FILTER_LINEAR
    }
}

/// What the layer was last given: the visible part and the filter.
static SHOWN: std::sync::Mutex<Option<([f64; 4], u32)>> = std::sync::Mutex::new(None);

#[repr(C)]
#[derive(Clone, Copy)]
struct Rect {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

/// Forgets what the layer was given: a new swapchain resets its filters.
pub(crate) fn forget() {
    if let Ok(mut shown) = SHOWN.lock() {
        *shown = None;
    }
}

/// Shows, of the swapchain images of `extent`, the part [`visible_part`] names
/// for a picture the game wrote at `destination`, through the game's Metal
/// layer, with the filter for its ratio to the window. Nothing is done when
/// that is what the layer already shows; the layer itself is looked up only
/// when it changes, which is when the game's resolution does.
pub(crate) fn show(destination: Corners, extent: (u32, u32)) {
    let Some(part) = visible_part(destination, extent) else {
        return;
    };
    // The swapchain is made as large as the window in pixels, and made again
    // when the window changes; so it stands for the window here, which keeps
    // SDL and AppKit off this thread, the renderer's, on every frame.
    let from = (
        (part[2] * f64::from(extent.0)).round() as u32,
        (part[3] * f64::from(extent.1)).round() as u32,
    );
    let to = extent;
    let filter = layer_filter(from, to);
    {
        let Ok(mut shown) = SHOWN.lock() else {
            return;
        };
        if *shown == Some((part, filter)) {
            return;
        }
        *shown = Some((part, filter));
    }
    let layer = metal_layer();
    // SAFETY: lookups by name.
    let transaction = unsafe { objc_getClass(c"CATransaction".as_ptr()) };
    if layer.is_null() || transaction.is_null() {
        return;
    }
    let value = constant(if filter == FILTER_NEAREST {
        c"kCAFilterNearest"
    } else {
        c"kCAFilterLinear"
    });
    let send = objc_msgSend as *const ();
    // SAFETY: the messages' signatures as Core Animation declares them: begin
    // and commit take nothing, setDisableActions: a BOOL, setContentsRect: a
    // CGRect, the filter setters an object. The explicit transaction carries the
    // change from this thread, which runs no run loop; actions are off, so that
    // the rectangle is not animated.
    unsafe {
        let none = std::mem::transmute::<*const (), extern "C" fn(Id, Id)>(send);
        let flag = std::mem::transmute::<*const (), extern "C" fn(Id, Id, u8)>(send);
        let rect = std::mem::transmute::<*const (), extern "C" fn(Id, Id, Rect)>(send);
        let set = std::mem::transmute::<*const (), extern "C" fn(Id, Id, Id)>(send);
        none(transaction, selector(c"begin"));
        flag(transaction, selector(c"setDisableActions:"), 1);
        rect(
            layer,
            selector(c"setContentsRect:"),
            Rect {
                x: part[0],
                y: part[1],
                width: part[2],
                height: part[3],
            },
        );
        if !value.is_null() {
            set(layer, selector(c"setMagnificationFilter:"), value);
            set(layer, selector(c"setMinificationFilter:"), value);
        }
        none(transaction, selector(c"commit"));
    }
    if vulkan_tracing() {
        eprintln!(
            "cs2metal: the window shows {:.4}x{:.4} of the swapchain image, {}x{} pixels over {}x{}, filter {filter}",
            part[2], part[3], from.0, from.1, to.0, to.1
        );
    }
}

/// Whether the Vulkan trace is on.
fn vulkan_tracing() -> bool {
    std::env::var_os("CS2METAL_VULKAN_TRACE").is_some()
}

/// A Core Animation string constant by its symbol, such as `kCAFilterLinear`.
fn constant(symbol: &CStr) -> Id {
    // SAFETY: dlsym with a NUL-terminated name; the symbol, when found, is a
    // variable holding an object.
    unsafe {
        let p = libc::dlsym(libc::RTLD_DEFAULT, symbol.as_ptr()) as *const Id;
        if p.is_null() {
            std::ptr::null_mut()
        } else {
            *p
        }
    }
}

/// Whether `to` is `from` times the same whole number across and down.
fn whole_and_even(from: (u32, u32), to: (u32, u32)) -> bool {
    from.0 != 0
        && from.1 != 0
        && to.0 % from.0 == 0
        && to.1 % from.1 == 0
        && to.0 / from.0 == to.1 / from.1
        && to.0 >= from.0
}

/// The window's size in points and in pixels, for the trace.
pub(crate) fn window_line() -> String {
    let (points, pixels) = (
        window_size("SDL_GetWindowSize"),
        window_size("SDL_GetWindowSizeInPixels"),
    );
    format!(
        "window {}x{} points, {}x{} pixels",
        points.0, points.1, pixels.0, pixels.1
    )
}

/// One line for the trace: the window's size in points and in pixels, and the
/// layer's drawable size, contents gravity, and filters.
pub(crate) fn describe() -> String {
    let layer = metal_layer();
    if layer.is_null() {
        return format!("{}, no Metal layer found", window_line());
    }
    // SAFETY: drawableSize takes nothing and returns a CGSize, two doubles,
    // returned in registers on both of the host's architectures.
    let size = unsafe {
        std::mem::transmute::<*const (), extern "C" fn(Id, Id) -> Size>(objc_msgSend as *const ())
    };
    let drawable = size(layer, selector(c"drawableSize"));
    format!(
        "{}, layer drawable {}x{} gravity {} filters {}/{}",
        window_line(),
        drawable.width,
        drawable.height,
        text(object(layer, c"contentsGravity")),
        text(object(layer, c"magnificationFilter")),
        text(object(layer, c"minificationFilter")),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_full_height_picture_in_the_corner_is_the_part_shown() {
        assert_eq!(
            visible_part([0, 0, 1440, 1080], (1920, 1080)),
            Some([0.0, 0.0, 0.75, 1.0])
        );
        assert_eq!(
            visible_part([0, 0, 1920, 1440], (2560, 1440)),
            Some([0.0, 0.0, 0.75, 1.0])
        );
        assert_eq!(
            visible_part([0, 0, 1920, 1080], (1920, 1080)),
            Some([0.0, 0.0, 1.0, 1.0])
        );
        // Less tall, not at the corner, or larger: left alone.
        assert_eq!(visible_part([0, 0, 1440, 960], (1920, 1080)), None);
        assert_eq!(visible_part([240, 0, 1680, 1080], (1920, 1080)), None);
        assert_eq!(visible_part([0, 0, 2000, 1080], (1920, 1080)), None);
        assert_eq!(visible_part([0, 0, 0, 1080], (1920, 1080)), None);
    }

    #[test]
    fn the_layer_filter_follows_the_ratio() {
        assert_eq!(layer_filter((1440, 1080), (1920, 1080)), FILTER_LINEAR);
        assert_eq!(layer_filter((1920, 1080), (1920, 1080)), FILTER_NEAREST);
        assert_eq!(layer_filter((960, 540), (1920, 1080)), FILTER_NEAREST);
        assert_eq!(layer_filter((0, 0), (1920, 1080)), FILTER_LINEAR);
    }

    #[test]
    fn uneven_scaling_takes_the_linear_filter() {
        // Issue #5: 1920x1080 over 2560x1440.
        assert_eq!(
            blit_filter([0, 0, 1920, 1080], [0, 0, 2560, 1440], FILTER_NEAREST),
            Some(FILTER_LINEAR)
        );
        assert_eq!(
            blit_filter([0, 0, 1280, 720], [0, 0, 1920, 1080], FILTER_NEAREST),
            Some(FILTER_LINEAR)
        );
        // 4:3 stretched over 16:9.
        assert_eq!(
            blit_filter([0, 0, 1280, 960], [0, 0, 1920, 1080], FILTER_NEAREST),
            Some(FILTER_LINEAR)
        );
    }

    #[test]
    fn whole_even_scaling_and_one_to_one_keep_the_filter() {
        assert_eq!(
            blit_filter([0, 0, 960, 540], [0, 0, 1920, 1080], FILTER_NEAREST),
            None
        );
        assert_eq!(
            blit_filter([0, 0, 960, 540], [0, 0, 1920, 1080], FILTER_LINEAR),
            Some(FILTER_NEAREST)
        );
        assert_eq!(
            blit_filter([0, 0, 1920, 1080], [0, 0, 1920, 1080], FILTER_NEAREST),
            None
        );
        assert_eq!(
            blit_filter([0, 0, 1920, 1080], [0, 0, 1920, 1080], FILTER_LINEAR),
            None
        );
        assert_eq!(
            blit_filter([0, 0, 0, 0], [0, 0, 1920, 1080], FILTER_NEAREST),
            Some(FILTER_LINEAR)
        );
    }
}
