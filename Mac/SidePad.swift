import AppKit
import IOKit.hid

/// A composite USB gaming mouse can present its thumb pad as a separate keyboard.
/// Use the shared keyboard interface. The hardware journal owns only the assigned usages.
struct PadPlan {
    let routed: [Pair]
    let system: [Pair]
}

final class SidePad {
    enum Output: Equatable {
        case key(CGKeyCode)
        case button(UInt32)
    }

    static func output(_ usage: UInt64) throws -> Output {
        if (0x9_0000_0004...0x9_0000_0020).contains(usage) {
            return .button(UInt32(usage & 0xff) - 1)
        }
        if let key = Engine.keys.first(where: { 0x7_0000_0000 + UInt64($0.usage) == usage }) {
            return .key(CGKeyCode(key.code))
        }
        throw Problem("Unknown keypad output.")
    }

    // Let macOS handle ordinary keys. For software outputs, map the physical usage to
    // keyboard usage 0 (no action) on this device alone, then consume the raw reports.
    static func plan(_ pairs: [Pair], routeAll: Bool) -> PadPlan {
        let routed = pairs.filter { routeAll || $0.dst >> 32 == 9 }
        let sources = Set(routed.map(\.src))
        return PadPlan(
            routed: routed, system: pairs.map { sources.contains($0.src) ? Pair(src: $0.src, dst: 0x7_0000_0000) : $0 })
    }
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    /// When testing, no physical report can reach the system output path.
    var check: ((UInt32, Bool) -> Void)?
    private func receive(_ usage: UInt32, _ down: Bool) {
        guard gestures.bindings[usage] != nil else { return }
        if let check { check(usage, down) } else { gestures.input(usage, down) }
    }
    private lazy var gestures = PadGestures { [weak self] out, down, flags in self?.post(out, down, flags) }
    var inputInProgress: Bool { gestures.inputInProgress }
    func focus(_ scope: String) { gestures.focus(scope) }
    private let source = CGEventSource(stateID: .privateState)

    func connect(_ id: String, pairs: [Pair], dual: [UInt32: PadGestures.Binding]) throws {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess(),
            IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        else {
            throw Problem("Mouse buttons need Accessibility and Input Monitoring. Check Settings.")
        }
        let parts = id.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { throw Problem("Select a gaming mouse keypad.") }
        let manager = IOHIDManagerCreate(nil, 0)
        IOHIDManagerSetDeviceMatching(manager, ["VendorID": parts[0], "ProductID": parts[1]] as CFDictionary)
        let items = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        let pads = items.filter { IOHIDDeviceConformsTo($0, 1, 6) && !IOHIDDeviceConformsTo($0, 1, 2) }
        guard pads.count == 1, let pad = pads.first,
            IOHIDDeviceGetProperty(pad, "Transport" as CFString) as? String == "USB",
            let product = IOHIDDeviceGetProperty(pad, "Product" as CFString) as? String,
            product.localizedCaseInsensitiveContains("mouse"),
            let location = IOHIDDeviceGetProperty(pad, "LocationID" as CFString) as? NSNumber,
            items.contains(where: {
                IOHIDDeviceConformsTo($0, 1, 2)
                    && IOHIDDeviceGetProperty($0, "LocationID" as CFString) as? NSNumber == location
            })
        else { throw Problem("Connect one USB mouse with its own keypad. Other keyboards were left alone.") }
        let elements = IOHIDDeviceCopyMatchingElements(pad, nil, 0) as? [IOHIDElement] ?? []
        let codes = Set(elements.filter { IOHIDElementGetUsagePage($0) == 7 }.map { IOHIDElementGetUsage($0) })
        for pair in pairs {
            guard codes.contains(UInt32(pair.src & 0xffff)) else {
                throw Problem("A configured button is missing on this mouse keypad.")
            }
            let usage = UInt32(pair.src & 0xffff)
            gestures.bindings[usage] = try dual[usage] ?? .init(tap: Self.output(pair.dst))
        }
        focus(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
        let result = IOHIDDeviceOpen(pad, 0)
        switch result {
        case kIOReturnSuccess: break
        case kIOReturnNotPermitted, kIOReturnNotPrivileged:
            throw Problem("macOS refused shared keypad access. Check Input Monitoring and other mouse utilities.")
        case kIOReturnExclusiveAccess: throw Problem("Another app has exclusive access to the keypad.")
        default: throw Problem("Mouse keypad unavailable. Reconnect the mouse or check other remappers.")
        }
        self.manager = manager
        device = pad
        IOHIDDeviceRegisterInputValueCallback(
            pad,
            { context, result, _, value in
                guard result == kIOReturnSuccess, let context else { return }
                let element = IOHIDValueGetElement(value)
                guard IOHIDElementGetUsagePage(element) == 7 else { return }
                Unmanaged<SidePad>.fromOpaque(context).takeUnretainedValue().receive(
                    IOHIDElementGetUsage(element), IOHIDValueGetIntegerValue(value) != 0)
            }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(pad, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    private func post(_ output: Output, _ down: Bool, _ flags: CGEventFlags) {
        let event: CGEvent?
        switch output {
        case .key(let code):
            event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        case .button(let number):
            guard let position = CGEvent(source: nil)?.location, let button = CGMouseButton(rawValue: number) else {
                return
            }
            event = CGEvent(
                mouseEventSource: source, mouseType: down ? .otherMouseDown : .otherMouseUp,
                mouseCursorPosition: position, mouseButton: button)
            event?.setIntegerValueField(.mouseEventButtonNumber, value: Int64(number))
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        let combined = CGEventSource.flagsState(.combinedSessionState).union(flags)
        if case .key(let code) = output {
            event?.flags = outputFlags(code, combined, down: down)
        } else {
            event?.flags = combined
        }
        event?.post(tap: .cghidEventTap)
    }

    func disconnect() {
        guard let device else { return }
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
        gestures.reset()
        IOHIDDeviceClose(device, 0)
        self.device = nil
        self.manager = nil
    }
    deinit { disconnect() }
}

/// Single-threaded on the device run loop. The only timer is for an undecided dual-role press.
final class PadGestures {
    typealias Output = SidePad.Output
    struct Binding: Equatable {
        let tap: Output
        var hold: Output?
        var threshold = 0
        var scope = ""
    }
    var bindings: [UInt32: Binding] = [:]
    private var scope = ""
    private var pending = [UInt32: DispatchWorkItem]()
    private var layers = [UInt32: CGEventFlags]()
    var inputInProgress: Bool { !held.isEmpty || !pending.isEmpty || !layers.isEmpty }
    private var held = [UInt32: (Output, CGEventFlags)]()
    private let emit: (Output, Bool, CGEventFlags) -> Void

    init(emit: @escaping (Output, Bool, CGEventFlags) -> Void) { self.emit = emit }

    func focus(_ new: String) {
        guard scope != new else { return }
        scope = new
        reset()
    }
    private var modifiers: CGEventFlags { layers.values.reduce([]) { $0.union($1) } }
    private func press(_ usage: UInt32, _ out: Output) {
        let flags = modifiers
        held[usage] = (out, flags)
        emit(out, true, flags)
    }
    func promote(_ usage: UInt32) {
        guard let task = pending.removeValue(forKey: usage), let out = bindings[usage]?.hold else { return }
        task.cancel()
        if case .key(let code) = out {
            switch code {
            case 54, 55: layers[usage] = .maskCommand
            case 56, 60: layers[usage] = .maskShift
            case 58, 61: layers[usage] = .maskAlternate
            case 59, 62: layers[usage] = .maskControl
            default: press(usage, out)
            }
        } else {
            press(usage, out)
        }
    }
    func input(_ usage: UInt32, _ down: Bool) {
        if !down {
            if let task = pending.removeValue(forKey: usage), let binding = bindings[usage] {
                task.cancel()
                press(usage, binding.tap)
            }
            if let (out, flags) = held.removeValue(forKey: usage) { emit(out, false, flags) }
            layers.removeValue(forKey: usage)
            return
        }
        guard pending[usage] == nil, held[usage] == nil, layers[usage] == nil else { return }
        // Pressing a second button commits the hold immediately, even before the deadline.
        for code in Array(pending.keys) { promote(code) }
        if let b = bindings[usage], b.scope.isEmpty || b.scope == scope {
            if b.hold != nil {
                let task = DispatchWorkItem { [weak self] in self?.promote(usage) }
                pending[usage] = task
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(b.threshold), execute: task)
            } else {
                press(usage, b.tap)
            }
        } else if let out = try? SidePad.output(0x7_0000_0000 + UInt64(usage)) {
            press(usage, out)
        }
    }
    func reset() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
        layers.removeAll()
        for (out, flags) in held.values { emit(out, false, flags) }
        held.removeAll()
    }
}
