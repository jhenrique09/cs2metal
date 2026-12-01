//! How late the game's input arrives, and what taking it costs the main thread
//! (`CS2METAL_INPUT_TRACE=1`; docs/INPUT_DELIVERY_MEASUREMENT_2026-12-01.md).
//!
//! Each F13 key press the game takes from SDL is logged with the time on
//! `CLOCK_UPTIME_RAW`, the clock `tools/input-probe/inject` stamps the presses it
//! posts with. Every five seconds a line sums the time the main thread spent in
//! SDL's event calls, which is where AppKit hands SDL its events, and how many
//! events SDL handed over.

use std::sync::Mutex;
use std::time::Duration;

/// `SDL_EVENT_KEY_DOWN`.
const EVENT_KEY_DOWN: u32 = 0x300;
/// `SDL_SCANCODE_F13`.
const SCANCODE_F13: u32 = 104;
/// How often the cost line is written.
const PERIOD: Duration = Duration::from_secs(5);

/// Whether the trace is on.
pub(crate) fn enabled() -> bool {
    static ON: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *ON.get_or_init(|| std::env::var("CS2METAL_INPUT_TRACE").is_ok_and(|v| v == "1"))
}

unsafe extern "C" {
    /// macOS's `clock_gettime_nsec_np` (time.h).
    fn clock_gettime_nsec_np(clock: u32) -> u64;
}

/// macOS's `CLOCK_UPTIME_RAW` (time.h).
const CLOCK_UPTIME_RAW: u32 = 8;

/// Now on `CLOCK_UPTIME_RAW`, in nanoseconds.
pub(crate) fn uptime_ns() -> u64 {
    // SAFETY: a clock read with no pointers.
    unsafe { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
}

/// Whether the event's 128 bytes are an F13 press: its type at 0, its
/// scancode at 24 (`SDL_KeyboardEvent`).
pub(crate) fn is_f13_press(event: &[u8]) -> bool {
    let word = |at: usize| {
        event
            .get(at..at + 4)
            .map(|b| u32::from_ne_bytes([b[0], b[1], b[2], b[3]]))
    };
    word(0) == Some(EVENT_KEY_DOWN) && word(24) == Some(SCANCODE_F13)
}

/// The time spent in SDL's event calls and the events they handed over, since
/// the last line.
#[derive(Debug, Default)]
pub(crate) struct Cost {
    since_ns: u64,
    busy: Duration,
    calls: u64,
    events: u64,
}

impl Cost {
    /// Adds one call; returns the period's line once [`PERIOD`] has passed.
    pub(crate) fn add(&mut self, now_ns: u64, took: Duration, got_event: bool) -> Option<String> {
        if self.since_ns == 0 {
            self.since_ns = now_ns;
        }
        self.busy += took;
        self.calls += 1;
        self.events += u64::from(got_event);
        let elapsed = now_ns.saturating_sub(self.since_ns);
        if elapsed < PERIOD.as_nanos() as u64 {
            return None;
        }
        let seconds = elapsed as f64 / 1e9;
        let line = format!(
            "cs2metal: input: main thread in SDL's event calls {:.1} ms a second, {:.0} calls and {:.0} events a second",
            self.busy.as_secs_f64() * 1000.0 / seconds,
            self.calls as f64 / seconds,
            self.events as f64 / seconds
        );
        *self = Cost {
            since_ns: now_ns,
            ..Cost::default()
        };
        Some(line)
    }
}

static COST: Mutex<Cost> = Mutex::new(Cost {
    since_ns: 0,
    busy: Duration::ZERO,
    calls: 0,
    events: 0,
});

/// An event that reached the game by way of `source`: an F13 press is logged
/// with the time. `event` is the address of a 128-byte SDL_Event.
pub(crate) fn note_delivered(source: &str, event: u64) {
    if event == 0 {
        return;
    }
    // SAFETY: the caller's SDL_Event, which SDL filled.
    let bytes = unsafe { std::slice::from_raw_parts(event as *const u8, 128) };
    if is_f13_press(bytes) {
        eprintln!("cs2metal: input: F13 taken at {} by {source}", uptime_ns());
    }
}

/// Records one SDL event call of the main thread: how long it took, and the
/// event it filled, if any (`event` is its address, 0 for none).
pub(crate) fn note_call(took: Duration, event: u64) {
    note_delivered("SDL_PollEvent", event);
    let line = COST
        .lock()
        .ok()
        .and_then(|mut c| c.add(uptime_ns(), took, event != 0));
    if let Some(line) = line {
        eprintln!("{line}");
    }
}

/// `CS2METAL_APPKIT_UPDATE_CYCLE`: "0" registers AppKit's
/// `NSApplicationUpdateCycleEnabled` as NO, "1" as YES, before SDL creates the
/// application; unset leaves AppKit's own choice, which follows the SDK the
/// host was linked with.
pub(crate) fn update_cycle_choice() -> Option<bool> {
    match std::env::var("CS2METAL_APPKIT_UPDATE_CYCLE").ok()?.as_str() {
        "0" => Some(false),
        "1" => Some(true),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_an_f13_press_is_named() {
        let mut event = [0u8; 128];
        event[0..4].copy_from_slice(&EVENT_KEY_DOWN.to_ne_bytes());
        event[24..28].copy_from_slice(&SCANCODE_F13.to_ne_bytes());
        assert!(is_f13_press(&event));
        event[24..28].copy_from_slice(&4u32.to_ne_bytes());
        assert!(!is_f13_press(&event));
        assert!(!is_f13_press(&event[..10]));
    }

    #[test]
    fn the_cost_is_reported_per_second_after_a_period() {
        let mut cost = Cost::default();
        let start = 1_000_000_000;
        assert!(cost.add(start, Duration::from_millis(2), true).is_none());
        let mid = start + 2_000_000_000;
        assert!(cost.add(mid, Duration::from_millis(3), false).is_none());
        let end = start + 5_000_000_000;
        let line = cost
            .add(end, Duration::from_millis(5), true)
            .expect("a period has passed");
        assert!(line.contains("2.0 ms a second"), "{line}");
        assert!(line.contains("1 calls"), "{line}");
        // The next period starts empty.
        assert!(cost.add(end + 1, Duration::from_millis(1), false).is_none());
    }
}
