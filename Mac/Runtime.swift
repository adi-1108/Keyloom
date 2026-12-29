import AppKit
import ApplicationServices
import Carbon.HIToolbox
import IOKit

let eventStamp: Int64 = 0x4B_4C4F_4F4D

func modifierBits(_ flags: CGEventFlags) -> UInt64 {
    var bits: UInt64 = 0
    if flags.contains(.maskCommand) { bits |= 1 }
    if flags.contains(.maskAlternate) { bits |= 2 }
    if flags.contains(.maskControl) { bits |= 4 }
    if flags.contains(.maskShift) { bits |= 8 }
    return bits
}

func eventFlags(_ bits: Int) -> CGEventFlags {
    var result: CGEventFlags = []
    if bits & 1 != 0 { result.insert(.maskCommand) }
    if bits & 2 != 0 { result.insert(.maskAlternate) }
    if bits & 4 != 0 { result.insert(.maskControl) }
    if bits & 8 != 0 { result.insert(.maskShift) }
    return result
}

func outputFlags(_ code: CGKeyCode, _ flags: CGEventFlags, down: Bool = true) -> CGEventFlags {
    var result = flags
    if let key = Engine.byCode[Int(code)] {
        if key.function || (123...126).contains(code) { result.insert(.maskSecondaryFn) }
        if key.name.hasPrefix("keypad") || (123...126).contains(code) { result.insert(.maskNumericPad) }
    }
    let bit: CGEventFlags
    switch code {
    case 54, 55: bit = .maskCommand
    case 56, 60: bit = .maskShift
    case 58, 61: bit = .maskAlternate
    case 59, 62: bit = .maskControl
    default: return result
    }
    if down { result.insert(bit) } else { result.remove(bit) }
    return result
}

/// The tap has its own run loop. Its callback never waits for a UI operation,
/// reads a file, converts a string, or runs a macro. Only matching events hop to main.
final class KeyTap: @unchecked Sendable {
    let router = Router()
    /// The diagnostic listener ignores everything except its own random event tag.
    var diagnosticTag: Int64?
    private var capture: QuickBuffer?
    var onCancelRecording: (() -> Void)?
    func beginCapture(slot: Int, aliases: [Int] = []) {
        lock.withLock { capture = QuickBuffer(slot: slot, aliases: aliases) }
    }
    func endCapture() -> [RecordedKey]? {
        lock.withLock {
            defer { capture = nil }
            return capture?.keys
        }
    }
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var pump: CFRunLoop?
    private var generation = 0
    private var ignoring = false
    private var scope = ""
    var onTrigger: ((Int) -> Void)?
    var onFailure: (() -> Void)?
    var skipFront: Bool {
        get { lock.withLock { ignoring } }
        set { lock.withLock { ignoring = newValue } }
    }
    var running: Bool { lock.withLock { tap }.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    func install(_ snapshot: Snapshot, scope: String) {
        let fresh = Router()
        fresh.install(snapshot.library, snapshot.plan, scope: scope)
        lock.withLock {
            self.scope = scope
            generation &+= 1
            router.adoptBindings(fresh)
        }
    }
    func focus(scope: String, skip: Bool) {
        lock.withLock {
            generation &+= 1
            self.scope = scope
            ignoring = skip
            router.focus(scope)
        }
    }
    var inputInProgress: Bool { lock.withLock { router.inputInProgress || capture != nil } }
    func dismissPage() { lock.withLock { router.cancelPage() } }
    func isOpen(_ index: Int) -> Bool { lock.withLock { router.activePage == Router.page + index + 1 } }
    func start() throws {
        if running { return }
        stop()
        guard AXIsProcessTrusted() else { throw Problem("Allow Keyloom in Accessibility to use macro shortcuts.") }
        let events = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap,
                options: .defaultTap, eventsOfInterest: CGEventMask(events),
                callback: { _, type, event, info in
                    guard let info else { return Unmanaged.passUnretained(event) }
                    let owner = Unmanaged<KeyTap>.fromOpaque(info).takeUnretainedValue()
                    return owner.filter(type, event) ? nil : Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let loopSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        else {
            throw Problem("macOS blocked the keyboard shortcut listener. Check Accessibility and Input Monitoring.")
        }
        lock.withLock {
            tap = port
            source = loopSource
        }
        let worker = Thread { [self] in
            _ = blood_thread_enter()
            defer { blood_thread_leave() }
            guard blood_last_trap_code() == 0, let loop = CFRunLoopGetCurrent() else {
                DispatchQueue.main.async { [weak self] in
                    self?.stop()
                    self?.onFailure?()
                }
                return
            }
            let current = lock.withLock {
                guard self.source === loopSource else { return false }
                pump = loop
                return true
            }
            guard current else { return }
            let mode = CFRunLoopMode(rawValue: "Keyloom.Shortcuts" as CFString)
            CFRunLoopAddSource(loop, loopSource, mode)
            if CFRunLoopSourceIsValid(loopSource) { CFRunLoopRunInMode(mode, .greatestFiniteMagnitude, false) }
            CFRunLoopRemoveSource(loop, loopSource, mode)
        }
        worker.name = "Keyloom shortcuts"
        worker.qualityOfService = .userInteractive
        worker.start()
        CGEvent.tapEnable(tap: port, enable: true)
        guard running else {
            stop()
            throw Problem("Could not start the shortcut listener.")
        }
    }

    func stop() {
        let (port, previous, loop) = lock.withLock {
            let old = (tap, source, pump)
            tap = nil
            source = nil
            pump = nil
            generation &+= 1
            router.clear()
            return old
        }
        if let port { CFMachPortInvalidate(port) }
        if let previous { CFRunLoopSourceInvalidate(previous) }
        if let loop { CFRunLoopStop(loop) }
    }
    func filter(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let port = lock.withLock {
                router.clear()
                return tap
            }
            if type == .tapDisabledByTimeout, let port { CGEvent.tapEnable(tap: port, enable: true) }
            if !running { DispatchQueue.main.async { [weak self] in self?.onFailure?() } }
            return false
        }
        guard type == .keyDown || type == .keyUp,
            event.getIntegerValueField(.eventSourceUserData) != eventStamp
        else { return false }
        if let diagnosticTag, event.getIntegerValueField(.eventSourceUserData) != diagnosticTag { return false }
        let phase: UInt64 = type == .keyUp ? 2 : (event.getIntegerValueField(.keyboardEventAutorepeat) != 0 ? 1 : 0)
        let code = UInt64(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = modifierBits(event.flags)
        let (hit, version, close) = lock.withLock { () -> (Int, Int, Bool) in
            if phase == 0 && !ignoring, let recording = capture,
                !recording.stops.contains(Int(truncatingIfNeeded: code &+ 128 * flags))
            {
                if code == 53 || IsSecureEventInputEnabled() || !recording.append(code: code, flags: flags) {
                    capture = nil
                    DispatchQueue.main.async { [weak self] in self?.onCancelRecording?() }
                    return (-1, generation, false)
                }
                return (0, generation, false)
            }
            let wasOpen = router.activePage != 0
            let hit = ignoring && phase == 0 ? 0 : router.route(code, flags, phase)
            return (hit, generation, wasOpen && phase == 0 && hit == 0)
        }
        if hit > 0 || close {
            let index = (close ? Router.page : hit) - 1
            if Thread.isMainThread {
                onTrigger?(index)
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.lock.withLock({ self.generation == version && self.tap != nil }),
                        self.scope == (NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
                    else { return }
                    self.onTrigger?(index)
                }
            }
        }
        return hit != 0
    }
}

@MainActor
final class Runner {
    private var task: Task<Void, Never>?
    var previous: NSRunningApplication?
    var failure: ((String) -> Void)?
    var changed: ((Bool) -> Void)?
    func cancel() {
        task?.cancel()
        task = nil
        changed?(false)
    }

    func start(
        _ plan: Compiled, scope: String, initial: NSRunningApplication?,
        beforeStep: ((Int, NSRunningApplication?) async throws -> Void)? = nil
    ) {
        guard task == nil else {
            failure?("Another macro is still running. Use Stop macro in the menu bar to cancel it.")
            return
        }
        changed?(true)
        task = Task { @MainActor [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.task = nil
                    self?.changed?(false)
                }
            }
            do {
                try Task.checkCancellation()
                if plan.steps.contains(where: { $0.op == "imageClick" }) && !CGPreflightScreenCaptureAccess() {
                    throw Problem("Allow Screen Recording in Settings before starting an image-based macro.")
                }
                var target = initial
                var launched = false
                var last = self?.previous
                let pointer = plan.steps.contains(where: { $0.op == "dragFrom" }) ? CGEvent(source: nil)?.location : nil
                let effect =
                    try plan.steps.contains(where: { $0.op == "clipboard" && $0.value == "%Parameter%" })
                    ? ImportedActions.parameter() : nil
                if !scope.isEmpty && target?.bundleIdentifier != scope {
                    throw Problem("This macro is limited to \(scope).")
                }
                for (index, step) in plan.steps.enumerated() {
                    try Task.checkCancellation()
                    if let beforeStep {
                        try await beforeStep(index, target)
                        try Task.checkCancellation()
                        try Self.requireFocus(target)
                    }
                    switch step.op {
                    case "wait": try await Task.sleep(for: .milliseconds(step.delay))
                    case "app":
                        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: step.value) else {
                            throw Problem("App not found. Choose a different app for this rule.")
                        }
                        target = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                        launched = true
                    case "previous":
                        try await Task.sleep(for: .milliseconds(75))
                        try Self.requireFocus(target)
                        guard let prior = last, !prior.isTerminated, prior.activate() else {
                            throw Problem("Previous app unavailable.")
                        }
                        last = target
                        target = prior
                        launched = true
                    case "clipboard":
                        try Self.requireFocus(target)
                        try ImportedActions.copy(effect ?? step.value)
                    case "filter":
                        try await ImportedActions.filter(step.value)
                    case "clickAt", "imageClick":
                        try await Self.waitForTarget(target, launched: launched)
                        let point: CGPoint
                        let count: Int
                        if step.op == "imageClick" {
                            try await Task.sleep(for: .milliseconds(100))
                            guard let target else { throw Problem("No active app.") }
                            point = try await Pointer.locate(step.value, pid: target.processIdentifier).point
                            count = 1
                        } else {
                            (point, count) = try Pointer.coordinates(step.value)
                        }
                        try Task.checkCancellation()
                        try await Pointer.click(point, count: count, target: target)
                    case "dragFrom":
                        guard let pointer else { throw Problem("The original pointer position is unavailable.") }
                        try await Task.sleep(for: .milliseconds(180))
                        try Self.requireFocus(target)
                        try await Pointer.drag(Pointer.coordinates(step.value).0, to: pointer, target: target)
                    case "url", "chrome":
                        guard let url = URL(string: step.value),
                            let browser = step.op == "chrome"
                                ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome")
                                : NSWorkspace.shared.urlForApplication(toOpen: url)
                        else {
                            throw Problem("No app is available for that website.")
                        }
                        target = try await NSWorkspace.shared.open(
                            [url], withApplicationAt: browser, configuration: .init())
                        launched = true
                    case "text", "key":
                        try await Self.waitForTarget(target, launched: launched)
                        launched = false
                        if step.op == "key" {
                            try Self.post(code: CGKeyCode(step.code), flags: eventFlags(step.flags), text: [])
                            if plan.steps.count > 1 { try await Task.sleep(for: .milliseconds(24)) }
                        } else {
                            for packet in Self.packets(step.value) {
                                try Task.checkCancellation()
                                try Self.requireFocus(target)
                                try Self.post(code: packet.code, flags: [], text: packet.text)
                                try await Task.sleep(for: .milliseconds(packet.text.isEmpty ? 25 : 6))
                            }
                        }
                    default: throw Problem("Unsupported macro step.")
                    }
                }
            } catch is CancellationError {
                return
            } catch { if !Task.isCancelled { self?.failure?(error.localizedDescription) } }
        }
    }

    // Do not replace the clipboard or split a UTF-16 surrogate pair.
    nonisolated static func packets(_ text: String) -> [(code: CGKeyCode, text: [UInt16])] {
        var result: [(CGKeyCode, [UInt16])] = []
        var units: [UInt16] = []
        func flush() {
            if !units.isEmpty {
                result.append((0, units))
                units = []
            }
        }
        var previousCR = false
        for scalar in text.unicodeScalars {
            defer { previousCR = scalar.value == 13 }
            if scalar.value == 10 && previousCR { continue }
            if scalar.value == 10 || scalar.value == 13 || scalar.value == 9 {
                flush()
                result.append((scalar.value == 9 ? 48 : 36, []))
            } else {
                if units.count + scalar.utf16.count > 20 { flush() }
                units.append(contentsOf: scalar.utf16)
            }
        }
        flush()
        return result
    }

    static func requireFocus(_ target: NSRunningApplication?) throws {
        guard !IsSecureEventInputEnabled() else { throw Problem("Stopped before typing because secure input is on.") }
        guard let target, !target.isTerminated,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
        else {
            throw Problem("Stopped before typing because the active app changed.")
        }
    }

    private static func waitForTarget(_ target: NSRunningApplication?, launched: Bool) async throws {
        guard AXIsProcessTrusted() else { throw Problem("Allow Accessibility access to send keys.") }
        if launched {
            for _ in 0..<200 {
                if target?.isActive == true { break }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        try requireFocus(target)
        for _ in 0..<75 {
            try Task.checkCancellation()
            try requireFocus(target)
            if modifierBits(CGEventSource.flagsState(.combinedSessionState)) == 0 { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Problem("Release the shortcut keys before the macro types.")
    }
    private static let output = CGEventSource(stateID: .privateState)
    static func post(code: CGKeyCode, flags: CGEventFlags, text: [UInt16], testWindow: Bool = false) throws {
        guard let output,
            let down = CGEvent(keyboardEventSource: output, virtualKey: code, keyDown: true),
            let up = CGEvent(keyboardEventSource: output, virtualKey: code, keyDown: false)
        else {
            throw Problem("macOS could not create the key event.")
        }
        if !text.isEmpty { down.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
        for event in [down, up] {
            event.flags = text.isEmpty ? outputFlags(code, flags, down: event === down) : flags
            event.setIntegerValueField(.eventSourceUserData, value: eventStamp)
            if testWindow { event.postToPid(getpid()) } else { event.post(tap: .cgSessionEventTap) }
        }
    }
}

/// Device notifications avoid an idle polling timer. Coalesce the attach burst.
final class KeyboardChanges {
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var work: DispatchWorkItem?
    var changed: (() -> Void)?
    func watch() {
        guard port == nil, let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        port = p
        IONotificationPortSetDispatchQueue(p, .main)
        for event in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            guard let matching = IOServiceMatching("IOHIDDevice") as? [String: Any] else {
                stop()
                return
            }
            var keyboard = matching
            keyboard["DeviceUsagePage"] = 1
            keyboard["DeviceUsage"] = 6
            let status = IOServiceAddMatchingNotification(
                p, event, keyboard as CFDictionary,
                { context, iterator in
                    guard let context else { return }
                    let owner = Unmanaged<KeyboardChanges>.fromOpaque(context).takeUnretainedValue()
                    owner.drain(iterator)
                    owner.work?.cancel()
                    let update = DispatchWorkItem { [weak owner] in owner?.changed?() }
                    owner.work = update
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: update)
                }, Unmanaged.passUnretained(self).toOpaque(), &iterator)
            guard status == KERN_SUCCESS else {
                stop()
                return
            }
            iterators.append(iterator)
            drain(iterator)
        }
    }
    deinit { stop() }
    private func drain(_ iterator: io_iterator_t) {
        while true {
            let object = IOIteratorNext(iterator)
            if object == 0 { return }
            IOObjectRelease(object)
        }
    }
    func stop() {
        work?.cancel()
        for iterator in iterators { IOObjectRelease(iterator) }
        iterators.removeAll()
        if let port { IONotificationPortDestroy(port) }
        port = nil
    }
}
