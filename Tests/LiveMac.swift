import AppKit
import IOKit.hid
import SwiftUI

/// Host-only checks. Read USB descriptors without opening the keypad. All queued events target
/// a disposable, non-key window in this process. Never send events to the session or run user actions.
@MainActor enum LiveMac {
    static func usb(_ state: Snapshot) throws {
        let ids = Set(state.library.rules.filter { $0.enabled && $0.remap && !$0.device.isEmpty }.map(\.device))
        guard !ids.isEmpty else { throw Problem("No device rules to verify.") }
        for id in ids {
            let parts = id.split(separator: ":").compactMap { Int($0) }
            let manager = IOHIDManagerCreate(nil, 0)
            IOHIDManagerSetDeviceMatching(manager, ["VendorID": parts[0], "ProductID": parts[1]] as CFDictionary)
            let items = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
            let keyboards = items.filter { IOHIDDeviceConformsTo($0, 1, 6) && !IOHIDDeviceConformsTo($0, 1, 2) }
            let pointers = items.filter { IOHIDDeviceConformsTo($0, 1, 2) }
            print("Interfaces", items.count, "keypads", keyboards.count, "pointers", pointers.count)
            guard keyboards.count == 1, let pad = keyboards.first,
                IOHIDDeviceGetProperty(pad, "Transport" as CFString) as? String == "USB",
                let product = IOHIDDeviceGetProperty(pad, "Product" as CFString) as? String,
                product.localizedCaseInsensitiveContains("mouse"),
                let location = IOHIDDeviceGetProperty(pad, "LocationID" as CFString) as? NSNumber,
                pointers.contains(where: {
                    IOHIDDeviceGetProperty($0, "LocationID" as CFString) as? NSNumber == location
                })
            else { throw Problem("Cannot verify a single USB keypad and paired pointer.") }
            let elements = IOHIDDeviceCopyMatchingElements(pad, nil, 0) as? [IOHIDElement] ?? []
            let codes = Set(elements.filter { IOHIDElementGetUsagePage($0) == 7 }.map { IOHIDElementGetUsage($0) })
            let expected = Set(
                zip(state.library.rules, state.plan).compactMap { rule, plan -> UInt32? in
                    rule.enabled && rule.remap && rule.device == id ? UInt32(plan.source & 0xffff) : nil
                })
            print(
                "Keypad descriptor covers", expected.intersection(codes).count, "of", expected.count, "assigned inputs")
            guard expected.isSubset(of: codes) else {
                throw Problem("Some assignments are missing from the USB descriptor.")
            }
        }
    }
    static func wait(_ ready: () -> Bool) throws {
        let end = Date().addingTimeInterval(2)
        while !ready() && end.timeIntervalSinceNow > 0 { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        guard ready() else { throw Problem("AppKit check timed out.") }
    }
    static func host() -> NSWindow {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 430, height: 120), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.orderBack(nil)
        return window
    }
    @MainActor final class EventWindow {
        let window: NSWindow
        private var monitor: Any?
        private var count = 0
        private let stamp = Int64.random(in: 10000...99_999_999)
        init(tap: KeyTap) throws {
            window = LiveMac.host()
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                guard let self, let cg = event.cgEvent, cg.getIntegerValueField(.eventSourceUserData) == self.stamp
                else { return event }
                if tap.filter(cg.type, cg) { self.count += 1 }
                return nil
            }
            guard monitor != nil else { throw Problem("The local event monitor could not start.") }
        }
        func deliver(_ cg: CGEvent) throws {
            cg.setIntegerValueField(.eventSourceUserData, value: stamp)
            guard let event = NSEvent(cgEvent: cg) else { throw Problem("Cannot create the local event.") }
            let before = count
            NSApp.postEvent(event, atStart: true)
            guard
                let next = NSApp.nextEvent(
                    matching: [.keyDown, .keyUp], until: Date().addingTimeInterval(0.3), inMode: .default, dequeue: true
                ),
                next.cgEvent?.getIntegerValueField(.eventSourceUserData) == stamp
            else { throw Problem("Event queue unavailable.") }
            NSApp.sendEvent(next)
            guard count == before + 1 else { throw Problem("AppKit event did not route.") }
        }
        func close() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            window.close()
        }
    }
    static func windows(_ state: Snapshot) throws {
        let window = host()
        defer { window.close() }
        let clip = NSPasteboard.general.changeCount
        let model = AppModel(store: Store(), isolated: true)
        func snap<V: View>(_ view: V, _ name: String) throws {
            let content = NSHostingView(rootView: view)
            window.contentView = content
            window.setContentSize(content.fittingSize)
            content.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
                throw Problem("Window not available.")
            }
            content.cacheDisplay(in: content.bounds, to: rep)
            guard let bytes = rep.representation(using: .png, properties: [:]) else { throw Problem("No image.") }
            try bytes.write(to: URL(fileURLWithPath: ".build/12-qa/" + name + ".png"))
        }
        try snap(GroupEditor(model: model, draft: SmartGroup(name: "Editing", action: "dragFrom")), "group-final")
        let pad = Rule(
            name: "Mouse palette", kind: "remap", trigger: "2", target: "f16", device: "1:2", hold: "leftShift",
            holdMS: 250)
        try snap(Editor(model: model, draft: Draft(rule: pad, revision: "")), "hold-final")
        let rule = Rule(
            name: "Debug test", enabled: true, trigger: "f19",
            actions: [Action(kind: "wait", value: "20"), Action(kind: "wait", value: "20")])
        let session = DebugSession(rule: rule, plan: try Engine.compile(Library(rules: [rule]))[0], canStep: true)
        session.show(test: nil, previous: nil, close: {})
        defer { session.close() }
        session.step()
        try wait { !session.busy }
        guard session.index == 1, !session.finished else {
            throw Problem("Step did not pause at action two. " + session.note)
        }
        session.step()
        try wait { session.finished }
        guard session.note.contains("completed"), NSPasteboard.general.changeCount == clip else {
            throw Problem("Step failed or clipboard changed.")
        }
        print("Live Debug panel stopped before the second action, finished on Step and left clipboard unchanged")
        var output = [Bool]()
        let gestures = PadGestures { _, down, _ in output.append(down) }
        gestures.bindings[31] = .init(tap: .key(106), hold: .button(6), threshold: 135)
        gestures.input(31, true)
        try wait { output == [true] }
        gestures.input(31, false)
        guard output == [true, false] else { throw Problem("Hold never released.") }
        print("Timed hold and release on the active main loop passed")
    }
}
