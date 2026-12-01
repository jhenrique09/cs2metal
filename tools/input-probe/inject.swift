// Posts input to the frontmost app through the HID event tap, for measuring how
// late the game's SDL hands it over (docs/INPUT_DELIVERY_MEASUREMENT_2026-12-01.md):
// F13 presses, a key no game binds, each logged with the time it was posted on
// CLOCK_UPTIME_RAW, the clock the host's input trace uses; and, meanwhile,
// relative mouse movement at a steady rate, to load the event path.
//   swiftc -O inject.swift -o inject && ./inject SECONDS KEYS_PER_SECOND MOUSE_HZ > posted.txt
// Synthetic events do not pass through the HID driver of a real mouse.
import CoreGraphics
import Foundation

let args = CommandLine.arguments
let seconds = args.count > 1 ? Double(args[1])! : 10
let keysPerSecond = args.count > 2 ? Double(args[2])! : 20
let mouseHz = args.count > 3 ? Double(args[3])! : 0
let f13: CGKeyCode = 105

func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

let source = CGEventSource(stateID: .hidSystemState)
let start = now()
let end = start + UInt64(seconds * 1e9)
let keyEvery = UInt64(1e9 / keysPerSecond)
setvbuf(stdout, nil, _IOLBF, 0)
let mouseEvery = mouseHz > 0 ? UInt64(1e9 / mouseHz) : 0
var nextKey = start + keyEvery
// No mouse movement at all when its rate is zero.
var nextMouse = mouseEvery > 0 ? start + mouseEvery : UInt64.max
var keys = 0, moves = 0
var sign: Int64 = 1
while now() < end {
    let t = now()
    if t >= nextKey {
        let down = CGEvent(keyboardEventSource: source, virtualKey: f13, keyDown: true)!
        let posted = now()
        down.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: source, virtualKey: f13, keyDown: false)!.post(tap: .cghidEventTap)
        print("posted key \(posted)")
        keys += 1
        nextKey += keyEvery
    }
    if t >= nextMouse {
        let location = CGEvent(source: nil)!.location
        let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: location, mouseButton: .left)!
        move.setIntegerValueField(.mouseEventDeltaX, value: sign)
        sign = -sign
        move.post(tap: .cghidEventTap)
        moves += 1
        nextMouse = nextMouse > UInt64.max - mouseEvery ? UInt64.max : nextMouse + mouseEvery
    }
    let wake = min(nextKey, nextMouse, end)
    let wait = wake > now() ? wake - now() : 0
    if wait > 200_000 { usleep(UInt32((wait - 100_000) / 1000)) }
}
FileHandle.standardError.write("posted \(keys) keys and \(moves) mouse moves in \(seconds) s\n".data(using: .utf8)!)
