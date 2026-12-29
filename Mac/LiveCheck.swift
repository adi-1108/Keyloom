import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import SwiftUI

struct MouseProgress {
    let assigned: Set<UInt32>
    private var down = Set<UInt32>()
    private var released = Set<UInt32>()
    init(assigned: Set<UInt32>) { self.assigned = assigned }
    var completed: Int { released.count }
    var done: Bool { !assigned.isEmpty && released == assigned }
    mutating func receive(_ button: UInt32, _ pressed: Bool) {
        guard assigned.contains(button) else { return }
        if pressed { down.insert(button) } else if down.remove(button) != nil { released.insert(button) }
    }
}

/// AppKit queue, process-targeted output and the session tap are separate checks.
/// Never dispatch a user action, keep a keystroke log or change the clipboard.
@MainActor final class LiveCheck: ObservableObject {
    @Published var results: [String: String] = [:]
    @Published private(set) var running = false
    @Published private(set) var testingPad = false
    @Published private(set) var mouseStatus = ""
    private var timeout: DispatchWorkItem?
    private var screenCheck: Task<Void, Never>?
    private var monitor: Any?
    private var testTap: KeyTap?
    private var testHardware: Hardware?
    private var resultRevision: String?
    func prepare(for revision: String?) {
        if resultRevision != revision {
            results = [:]
            resultRevision = revision
        }
        if !testingPad { mouseStatus = "" }
    }
    var changed: (() -> Void)?

    func stop() {
        screenCheck?.cancel()
        screenCheck = nil
        timeout?.cancel()
        timeout = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        testTap?.stop()
        testTap = nil
        if let testHardware {
            do { try testHardware.sync(nil) } catch {
                mouseStatus = "Could not restore keypad. Reconnect it or reopen Keyloom."
                results["Mouse input"] = "Check restoration"
            }
            self.testHardware = nil
        }
        if testingPad, results["Mouse input"]?.hasPrefix("Testing") == true {
            results["Mouse input"] = "Incomplete · " + mouseStatus
        }
        testingPad = false
        running = false
        changed?()
    }
    private func limit(_ seconds: Double) {
        let work = DispatchWorkItem { [weak self] in self?.stop() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
    func run(_ state: Snapshot, report: Doctor) {
        guard !running, !IsSecureEventInputEnabled(), NSApp.isActive, NSApp.keyWindow != nil else { return }
        prepare(for: state.revision)
        results = results.filter { $0.key == "Mouse input" || $0.key == "Original key" }
        running = true
        do {
            let tag = Int64.random(in: 100_000...Int64(Int32.max))
            let probe = KeyTap()
            probe.install(state, scope: "")
            let history = state.library.rules.firstIndex {
                $0.enabled && $0.leader == "f16" && $0.trigger == "v" && $0.scope.isEmpty
            }
            let trial = Rule(
                id: "scratch", name: "Scratch", enabled: true, trigger: "ctrl+opt+shift+cmd+f20",
                actions: [.make("app")])
            let scratch = try Snapshot(Store.encode(Library(rules: [trial])))
            if history == nil { probe.install(scratch, scope: "") }
            var presses = [Int]()
            probe.onTrigger = { index in presses.append(index) }
            results["App shortcut"] = "No response"
            results["Window output"] = "No response"
            results["Global shortcut"] = report.conflicts.isEmpty ? "Needs access" : "Other tools active"
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                guard let self, let cg = event.cgEvent else { return event }
                let stamp = cg.getIntegerValueField(.eventSourceUserData)
                if stamp == tag {
                    _ = probe.filter(cg.type, cg)
                    if event.type == .keyUp {
                        if let history, presses.count == 2, presses[0] >= Router.page, presses[1] == history {
                            self.results["App shortcut"] = "Passed · F16 then V"
                        } else if history == nil && presses == [0] {
                            self.results["App shortcut"] = "Passed"
                        }
                    }
                    return nil
                }
                if stamp == eventStamp {
                    if event.type == .keyDown && event.characters == "k" { self.results["Window output"] = "Passed" }
                    return nil
                }
                return event
            }
            guard monitor != nil else { throw Problem("Could not observe the scratch window.") }
            func deliver(_ slot: Int, system: Bool) throws {
                for down in [true, false] {
                    guard let cg = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(slot % 128), keyDown: down)
                    else {
                        throw Problem("Could not create the test event.")
                    }
                    cg.flags = eventFlags(slot / 128)
                    cg.setIntegerValueField(.eventSourceUserData, value: system ? tag + 1 : tag)
                    if system {
                        cg.post(tap: .cgSessionEventTap)
                    } else if let event = NSEvent(cgEvent: cg) {
                        NSApp.postEvent(event, atStart: false)
                    }
                }
            }
            if let history {
                try deliver(state.plan[history].prefix, system: false)
                try deliver(state.plan[history].slot, system: false)
            } else {
                try deliver(scratch.plan[0].slot, system: false)
            }
            if CGPreflightPostEventAccess() {
                try Runner.post(code: 40, flags: [], text: [107], testWindow: true)
            } else {
                results["Window output"] = "Accessibility needed"
            }
            if report.conflicts.isEmpty && AXIsProcessTrusted() && CGPreflightPostEventAccess() {
                let listener = KeyTap()
                listener.diagnosticTag = tag + 1
                listener.install(scratch, scope: Bundle.main.bundleIdentifier ?? "")
                listener.onTrigger = { [weak self] index in
                    if index == 0 { self?.results["Global shortcut"] = "Passed" }
                }
                testTap = listener
                do {
                    try listener.start()
                    try Runner.requireFocus(NSRunningApplication.current)
                    results["Global shortcut"] = "No response"
                    try deliver(scratch.plan[0].slot, system: true)
                } catch { results["Global shortcut"] = "Unavailable" }
            }
            // Only inspect our own window. No image leaves this task.
            if CGPreflightScreenCaptureAccess(), let number = NSApp.keyWindow?.windowNumber, number > 0 {
                results["Screen access"] = "No response"
                screenCheck = Task { [weak self] in
                    do {
                        let content = try await SCShareableContent.excludingDesktopWindows(
                            true, onScreenWindowsOnly: true)
                        try Task.checkCancellation()
                        guard
                            let window = content.windows.first(where: {
                                $0.windowID == CGWindowID(number) && $0.owningApplication?.processID == getpid()
                            })
                        else { throw Problem("Keyloom window unavailable.") }
                        let config = SCStreamConfiguration()
                        config.width = 128
                        config.height = 96
                        config.showsCursor = false
                        let frame = try await SCScreenshotManager.captureImage(
                            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
                        try Task.checkCancellation()
                        self?.results["Screen access"] = frame.width > 0 ? "Passed · Keyloom only" : "Unavailable"
                    } catch { if !Task.isCancelled { self?.results["Screen access"] = "Unavailable" } }
                }
            }
            limit(2.5)
        } catch {
            results["Check"] = "Unavailable"
            stop()
        }
    }

    func testMouse(_ id: String, state: Snapshot, report: Doctor, hardware: Hardware) {
        guard !running, report.conflicts.isEmpty, NSApp.isActive else { return }
        let set = zip(state.library.rules, state.plan).compactMap { rule, binding -> Pair? in
            guard rule.enabled, rule.remap, rule.device == id else { return nil }
            return Pair(src: binding.source, dst: binding.destination)
        }
        guard !set.isEmpty else { return }
        let inputs = Set(set.map { UInt32($0.src & 0xffff) })
        prepare(for: state.revision)
        var progress = MouseProgress(assigned: inputs)
        let probe = Hardware.Probe(id: id) { [weak self] usage, down in
            guard let self, self.testingPad else { return }
            progress.receive(usage, down)
            self.mouseStatus = "\(progress.completed) of \(inputs.count) buttons pressed and released"
            self.results["Mouse input"] = "Testing · " + self.mouseStatus
            if progress.done {
                self.results["Mouse input"] =
                    self.results["Original key"] == nil ? "Passed · \(inputs.count) buttons" : "Review original keys"
                DispatchQueue.main.async { [weak self] in self?.stop() }
            }
        }
        do {
            testHardware = hardware
            try hardware.sync(state, probe: probe)
            guard hardware.mappedIDs.contains(id) else { throw Problem("Connect the mouse keypad and retry.") }
            let codes = Set(inputs.compactMap { usage in Engine.keys.first(where: { $0.usage == Int(usage) })?.code })
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                guard codes.contains(Int(event.keyCode)) else { return event }
                self?.results["Original key"] = "Also received · check other keyboards"
                return nil
            }
            running = true
            testingPad = true
            results["Original key"] = nil
            mouseStatus = "0 of \(inputs.count) buttons pressed and released"
            results["Mouse input"] = "Testing · " + mouseStatus
            limit(45)
        } catch {
            mouseStatus = error.localizedDescription
            results["Mouse input"] = "Unavailable"
            stop()
        }
    }
}

struct LiveTestView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var check: LiveCheck
    init(model: AppModel) {
        self.model = model
        check = model.liveCheck
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Live checks").font(.headline)
                Spacer()
                if check.running {
                    Button("Stop") { check.stop() }
                } else {
                    if let pad = model.diagnosis?.devices.first(where: { $0.requiresKeypad && $0.connected }) {
                        Button("Test mouse…") { model.confirmMouseTest(pad.id) }
                            .disabled(
                                model.runningMacro || model.preview != nil || model.diagnosis?.conflicts.isEmpty != true
                                    || !model.trusted
                                    || !model.posting
                                    || model.inputMonitoring != "granted")
                    }
                    Button("Run live check") { model.runLiveCheck() }.disabled(model.canPause)
                }
            }
            Text(
                model.canPause
                    ? "Pause for the shortcut check. Test mouse will ask before pausing."
                    : "Tests the app without running your macros. The global shortcut needs access and both original tools closed."
            ).font(.callout).foregroundStyle(.secondary)
            if check.testingPad {
                Text(
                    "Press and release each assigned button once. The keypad stays muted across apps for up to 45 seconds. Close this window or choose Stop to end the test."
                ).font(.callout)
            } else if !check.mouseStatus.isEmpty && check.results["Mouse input"] == "Unavailable" {
                Text(check.mouseStatus).font(.callout)
            }
            if !check.running || check.testingPad {
                ForEach(check.results.keys.sorted(), id: \.self) { key in
                    HStack {
                        Text(key)
                        Spacer()
                        Text(check.results[key] ?? "").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
