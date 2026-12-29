import AppKit

/// Read the source triggers independently. Deliver their Carbon codes as LOCAL
/// CGEvent objects to the app's filter, with no registered tap and no runner.
@main enum Replay {
    typealias Dict = [String: Any]
    struct Trial {
        let index: Int, scope: String
        let events: [CGEvent]
    }
    static func events(_ row: Dict) throws -> [CGEvent] {
        let code = row["KeyCode"] as! Int
        let mask = row["Modifiers"] as? Int ?? 0
        var flags = CGEventFlags()
        if mask & 256 != 0 { flags.insert(.maskCommand) }
        if mask & 512 != 0 { flags.insert(.maskShift) }
        if mask & 2048 != 0 { flags.insert(.maskAlternate) }
        if mask & 4096 != 0 { flags.insert(.maskControl) }
        return try [true, false].map { down in
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down) else {
                throw Problem("No event")
            }
            event.flags = flags
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
            return event
        }
    }

    @MainActor static func main() throws {
        _ = blood_thread_enter()
        defer { blood_thread_leave() }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let snapshot = try Store(directory: folder).load()
        #if LIVE
            let set = Set(CommandLine.arguments.dropFirst(3))
            if set.contains("usb") { try LiveMac.usb(snapshot) }
            if set.contains("windows") { try LiveMac.windows(snapshot) }
            guard set.contains("shortcuts") else { return }
        #endif
        let library = snapshot.library.rules
        let original = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(
            "Keyboard Maestro Macros.plist")
        let root = try PropertyListSerialization.propertyList(from: Data(contentsOf: original), format: nil) as! Dict
        let groups = root["MacroGroups"] as! [Dict]
        var trials = [Trial]()
        var pointerPlans = 0
        var checkedTemplate = false
        var clicks = 0
        var manual = 0
        var disabled = 0
        for group in groups {
            guard let macros = group["Macros"] as? [Dict] else { continue }
            for macro in macros {
                let id = "km-" + (macro["UID"] as! String).lowercased()
                let index = library.firstIndex(where: { $0.id == id })!
                let row = library[index]
                precondition(row.group == group["Name"] as? String)
                precondition(
                    row.enabled == (group["IsActive"] as? Bool != false && macro["IsActive"] as? Bool != false))
                precondition(!row.actions.contains { $0.kind == "maestro" })
                if row.actions.contains(where: { $0.kind == "dragFrom" }) { pointerPlans += 1 }
                if let image = row.actions.first(where: { $0.kind == "imageClick" }), !checkedTemplate {
                    let source = try ReferenceImage(image.value)
                    let pattern = try GrayImage(source.image)
                    var fixture = try GrayImage(
                        width: 640, height: 360, pixels: [UInt8](repeating: 40, count: 640 * 360))
                    for y in 0..<pattern.height {
                        for x in 0..<pattern.width {
                            fixture.pixels[(46 + y) * 640 + x + 80] = pattern.pixels[y * pattern.width + x]
                        }
                    }
                    let matches = fixture.find(pattern, tolerance: source.tolerance)
                    guard matches == [CGPoint(x: 80, y: 46)] else {
                        throw Problem("Template produced \(matches.count) matches")
                    }
                    print("Embedded image matched at the expected location")
                    checkedTemplate = true
                }
                if !row.enabled {
                    disabled += 1
                    continue
                }
                let targeting = group["Targeting"] as! Dict
                let scope = (targeting["TargetingApps"] as? [Dict])?.first?["BundleIdentifier"] as? String ?? ""
                precondition(row.scope == scope)
                let keys = (macro["Triggers"] as! [Dict]).filter { $0["MacroTriggerType"] as? String == "HotKey" }
                let leader = group["Activate"] as? String == "OnceWithPalette"
                if keys.isEmpty {
                    if row.kind == "command" {
                        manual += 1
                    } else {
                        precondition(leader && !row.leader.isEmpty && row.trigger.isEmpty)
                        clicks += 1
                    }
                }
                for key in keys {
                    let events = try (leader ? Self.events(group) : []) + Self.events(key)
                    trials.append(Trial(index: index, scope: scope, events: events))
                }
            }
        }
        let tap = KeyTap()
        tap.install(snapshot, scope: "")
        var hit = -1
        var consumed = 0
        tap.onTrigger = { hit = $0 }
        var direct = 0
        var palette = 0
        #if LIVE
            let check = try LiveMac.EventWindow(tap: tap)
            defer { check.close() }
        #endif
        for trial in trials {
            tap.focus(scope: trial.scope, skip: false)
            hit = -1
            for (i, event) in trial.events.enumerated() {
                #if LIVE
                    try check.deliver(event)
                #else
                    guard tap.filter(event.type, event) else { throw Problem("Unmatched source event \(trial.index)") }
                #endif
                if i == 0 && trial.events.count == 4 { precondition(hit >= Router.page) }
            }
            precondition(hit == trial.index)
            if trial.events.count == 4 { palette += 1 } else { direct += 1 }
        }
        print(
            "Original active triggers", trials.count, "direct", direct, "palette", palette, "menu", manual, "click",
            clicks, "disabled", disabled, "pointer plans", pointerPlans)
        for (i, rule) in library.enumerated() where rule.enabled && rule.id.hasPrefix("ke-") {
            let output = try SidePad.output(snapshot.plan[i].destination)
            switch output {
            case .key(let code): precondition(Engine.byCode[Int(code)]?.name == rule.target)
            case .button(let n): precondition("button\(n+1)" == rule.target)
            }
        }
        print("Side pad plans resolved", library.filter { $0.enabled && $0.id.hasPrefix("ke-") }.count)
        let batches = Int(CommandLine.arguments.last!) ?? 0
        guard batches > 0 else { return }
        for length in [2, 4] {
            var durations: [Double] = []
            for trial in trials where trial.events.count == length {
                tap.focus(scope: trial.scope, skip: false)
                for _ in 0..<batches {
                    let now = DispatchTime.now().uptimeNanoseconds
                    for _ in 0..<100 {
                        for event in trial.events { if tap.filter(event.type, event) { consumed += 1 } }
                    }
                    durations.append(Double(DispatchTime.now().uptimeNanoseconds - now) / 100_000)
                }
                precondition(hit == trial.index)
            }
            durations.sort()
            if !durations.isEmpty {
                print(
                    length == 2 ? "Direct" : "Two keys", durations.count * 100, "sequences. Median/p95 batch mean µs",
                    durations[durations.count / 2], durations[durations.count * 95 / 100])
            }
        }
        print("Consumed local events", consumed)
    }
}
