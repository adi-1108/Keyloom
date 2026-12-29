import AppKit
import Carbon

/// Opt-in comparison of a single palette only. Never runs a macro. The paused Keyloom window
/// must be frontmost throughout. Keyloom receives a synthetic event locally and
/// the running Keyboard Maestro receives F16 through the session event stream.
@main @MainActor
enum PaletteProbe {
    static let pid = ProcessInfo.processInfo.processIdentifier
    static let app = NSApplication.shared
    static let tap = KeyTap()
    static let palette = Palette()
    static var engine: Int32 = 0
    static var target: Int32 = 0

    static func windows() throws -> (Set<Int>, Set<Int>) {
        guard
            let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]]
        else {
            throw Problem("Window list unavailable.")
        }
        var local = Set<Int>()
        var remote = Set<Int>()
        for item in all {
            guard let owner = item[kCGWindowOwnerPID as String] as? Int32,
                let id = item[kCGWindowNumber as String] as? Int
            else { continue }
            if owner == engine { remote.insert(id) }
            if owner == pid { local.insert(id) }
            if let name = item[kCGWindowOwnerName as String] as? String,
                ["UserNotificationCenter", "SecurityAgent", "CoreServicesUIAgent", "loginwindow"].contains(name)
            {
                throw Problem("A system dialog is visible.")
            }
        }
        return (local, remote)
    }

    static func current() throws {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target,
            modifierBits(CGEventSource.flagsState(.hidSystemState)) == 0,
            !IsSecureEventInputEnabled()
        else { throw Problem("Benchmark lost focus or modifiers held. Stopping.") }
    }

    static var stage = "setup"
    static func spin(_ predicate: () throws -> Bool) throws {
        let limit = Date().addingTimeInterval(1.5)
        while try !predicate() {
            guard Date() < limit else {
                throw Problem(
                    "Timed out at \(stage). Active \(app.isActive), key \(app.keyWindow != nil), page \(tap.router.activePage)."
                )
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.0004))
        }
    }
    static func keys(_ code: CGKeyCode) throws -> [CGEvent] {
        try [true, false].map { down in
            guard let key = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else {
                throw Problem("No event")
            }
            key.flags = code == 106 ? .maskSecondaryFn : []
            return key
        }
    }

    static func measure(_ local: Bool) throws -> Double {
        let (before, other) = try windows()
        guard other.isEmpty else { throw Problem("A Keyboard Maestro window is already open.") }
        let pair = try keys(106)
        try current()
        stage = local ? "Keyloom palette" : "Maestro palette"
        let now = DispatchTime.now().uptimeNanoseconds
        for key in pair {
            if local {
                _ = tap.filter(key.type, key)
            } else {
                key.post(tap: .cgSessionEventTap)
            }
        }
        try spin {
            if let event = app.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) {
                app.sendEvent(event)
            }
            let (ours, theirs) = try windows()
            return local ? !ours.subtracting(before).isEmpty : !theirs.isEmpty
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - now) / 1_000_000
        stage += " close"
        if local {
            tap.dismissPage()
            palette.hide()
        } else {
            try current()
            guard !(try windows()).1.isEmpty else { throw Problem("Palette already hidden.") }
            for event in try keys(53) { event.post(tap: .cgSessionEventTap) }
        }
        try spin {
            let (ours, theirs) = try windows()
            return ours.subtracting(before).isEmpty && theirs.isEmpty
        }
        return elapsed
    }

    static func main() {
        _ = blood_thread_enter()
        defer { blood_thread_leave() }
        do {
            guard CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--test-f16",
                let count = Int(CommandLine.arguments[2]), (1...12).contains(count),
                let running = NSRunningApplication.runningApplications(
                    withBundleIdentifier: "com.stairways.keyboardmaestro.engine"
                ).first,
                CGPreflightPostEventAccess(),
                CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) > 2
            else { throw Problem("Not ready for the opt-in F16 check.") }
            engine = running.processIdentifier
            let state = try Store().load()
            let members =
                state.palettes.values.first { $0.first?.rule.scope == "" && $0.first?.rule.leader == "f16" } ?? []
            guard let status = LiveStatus.current() else { throw Problem("Open Keyloom first.") }
            guard members.count == 4, status.state == "Paused", status.revision == state.revision,
                let ref = ProcessInfo.processInfo.environment["KEYLOOM_TEST_SNAPSHOT"]
            else { throw Problem("No matching paused test profile.") }
            guard let installed = NSRunningApplication(processIdentifier: status.pid),
                installed.bundleIdentifier == AgentPort.bundleID
            else { throw Problem("No test window.") }
            target = installed.processIdentifier
            let file = "Keyboard Maestro Macros.plist"
            let saved = Store().directory.appendingPathComponent("Imports").appendingPathComponent(String(ref))
                .appendingPathComponent(file)
            let live = Store().directory.deletingLastPathComponent().appendingPathComponent("Keyboard Maestro")
                .appendingPathComponent(file)
            guard try Data(contentsOf: saved) == Data(contentsOf: live),
                !state.library.rules.contains(where: {
                    $0.enabled && ($0.trigger == "f16" || $0.trigger == "escape" || $0.alternates.contains("f16"))
                })
            else { throw Problem("Source macros changed or F16 is in use.") }
            tap.install(state, scope: "")
            tap.onTrigger = { index in
                if index >= Router.page { palette.show(members, revision: state.revision) { _ in palette.hide() } }
            }
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
            try current()
            for i in 0..<count {
                for local in (i % 2 == 0 ? [true, false] : [false, true]) {
                    let elapsed = try measure(local)
                    print(local ? "keyloom" : "maestro", elapsed)
                    fflush(stdout)
                }
            }
        } catch {
            print("Stopped", error.localizedDescription)
        }
    }
}
