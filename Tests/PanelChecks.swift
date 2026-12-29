import AppKit
import SwiftUI

/// Linked only into the capture build. No saved library, posted keys or global listeners.
@MainActor
enum PanelChecks {
    static let bounds = CGRect(x: -9000, y: -9000, width: 1440, height: 900)
    static func fixture() throws -> Data {
        let apps = [
            ("Notes", "n", "com.apple.Notes"), ("Safari", "s", "com.apple.Safari"),
            ("Calendar", "c", "com.apple.iCal"), ("Mail", "m", "com.apple.mail"),
            ("Finder", "f", "com.apple.finder"), ("Messages", "i", "com.apple.MobileSMS"),
            ("Preview", "p", "com.apple.Preview"), ("Music", "u", "com.apple.Music"),
        ]
        var rules = apps.map { name, key, bundle in
            Rule(
                id: "launch-" + key, name: name, enabled: true, trigger: key,
                actions: [Action(kind: "app", value: bundle)], leader: "f16", group: "Workspace")
        }
        for (name, key, action) in [
            ("Copy selection", "c", Action(kind: "key", value: "cmd+c")),
            ("Paste", "v", Action(kind: "key", value: "cmd+v")),
            ("Cut", "x", Action(kind: "key", value: "cmd+x")),
            ("Undo", "z", Action(kind: "key", value: "cmd+z")),
            ("Find a macro", "m", Action.make("findMacro")),
            ("Saved clips", "", Action.make("savedClips")),
        ] {
            rules.append(
                Rule(
                    id: "edit-" + action.kind + key, name: name, enabled: true, trigger: key, actions: [action],
                    leader: "f13", group: "Editing"))
        }
        var quick = Rule.examples[0]
        quick.enabled = true
        rules.append(quick)
        for id in 1...153 {
            rules.append(
                Rule(
                    id: "task-\(id)", name: "Task \(id)", enabled: true,
                    actions: [Action(kind: "wait", value: "50")], leader: "f14", group: "Tasks", columns: 4))
        }
        return try Store.encode(Library(rules: rules))
    }

    static func gallery(_ snapshot: (NSView, String) throws -> Void) throws {
        let sample = try Snapshot(fixture())
        guard let apps = sample.palettes[0], apps.count == 8, let edits = sample.palettes[8], edits.count == 6,
            let tasks = sample.palettes[15], tasks.count == 153,
            let compact = PaletteLayout(tasks, available: CGSize(width: 350, height: 300)),
            compact.scrolls, compact.columns == 1,
            let layout = PaletteLayout(apps, available: bounds.size),
            let second = PaletteLayout(edits, available: bounds.size)
        else { throw Problem("Unexpected palette layout.") }
        for cursor in [bounds.origin, CGPoint(x: bounds.maxX, y: bounds.maxY)] {
            let origin = layout.origin(at: cursor, inside: bounds)
            guard bounds.contains(CGRect(origin: origin, size: layout.size)) else {
                throw Problem("Panel outside screen.")
            }
        }
        let palette = Palette()
        palette.testBounds = bounds
        var chosen: String?
        palette.show(apps, revision: sample.revision) { _ in chosen = "stale" }
        palette.show(apps, revision: sample.revision) { chosen = $0?.id }
        palette.conserveMemory = true
        precondition(palette.drawForMeasurement())
        palette.chooseForTesting(apps[3].rule)
        guard chosen == apps[3].id else { throw Problem("Stale callback after reusing palette.") }
        precondition(!palette.hasPanel)
        palette.conserveMemory = false
        palette.show(apps, revision: sample.revision) { _ in }
        palette.hide()
        precondition(palette.hasPanel)
        palette.conserveMemory = true
        precondition(!palette.hasPanel)
        palette.reset()
        try capture(PaletteGrid(members: apps, layout: layout) { _ in }, "hotkeys", snapshot)
        try capture(PaletteGrid(members: edits, layout: second) { _ in }, "actions-dark", snapshot, dark: true)
    }

    private static func capture<V: View>(
        _ view: V, _ id: String, _ snapshot: (NSView, String) throws -> Void, dark: Bool = false
    ) throws {
        let panel = NSPanel(
            contentRect: NSRect(origin: bounds.origin, size: CGSize(width: 570, height: 654)),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let host = NSHostingView(rootView: view)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        panel.orderBack(nil)
        try snapshot(host, id)
    }

    static func captureEditors(_ model: AppModel, _ snapshot: (NSView, String) throws -> Void) throws {
        let sample = try Snapshot(fixture())
        guard let apps = sample.palettes[0], let rule = apps.first?.rule else { throw Problem("Missing sample apps.") }
        try capture(
            Editor(model: model, draft: Draft(rule: rule, revision: "", original: rule)), "palette-editor", snapshot)
        let quick = Rule.examples[0]
        try capture(Editor(model: model, draft: Draft(rule: quick, revision: "", original: quick)), "record", snapshot)
        let entries = apps.prefix(5).map { CommandChoice.macro($0.rule) {} }

        try capture(
            CommandList(
                title: "Find a macro", entries: entries, submit: { _ in }, queryAction: nil,
                query: .constant(""), index: .constant(0)), "search", snapshot)
    }

    struct Timing: Codable {
        let unit: String
        let batch: Int
        let samples: [Double]
    }

    static func benchmark(smoke: Bool) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .aqua)
        let data = try fixture()
        let state = try Snapshot(data)
        let tap = KeyTap()
        tap.install(state, scope: "")
        let panel = Palette()
        panel.testBounds = bounds
        defer { panel.reset() }
        var results = [String: Timing]()
        func measure(_ name: String, _ count: Int, batch: Int = 1, after: () -> Void = {}, body: () throws -> Void)
            rethrows
        {
            var samples = [Double]()
            for _ in 0..<(smoke ? min(count, 2) : count) {
                let start = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<batch { try body() }
                let ns = DispatchTime.now().uptimeNanoseconds - start
                after()
                samples.append(Double(ns) / Double(batch) / 1000)
            }
            results[name] = Timing(unit: "microseconds", batch: batch, samples: samples)
        }
        func key(_ code: CGKeyCode, flags: CGEventFlags = []) -> [CGEvent] {
            [true, false].map { down in
                let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
                event.flags = flags
                return event
            }
        }
        let leader = key(106)
        let other = key(105)
        let letter = key(45)
        let direct = key(45, flags: [.maskControl, .maskAlternate])
        func route(_ pair: [CGEvent]) {
            precondition(tap.filter(.keyDown, pair[0]) && tap.filter(.keyUp, pair[1]), "Unexpected pass through")
        }
        tap.onTrigger = { index in
            let page = index - Router.page
            precondition(tap.isOpen(page))
            panel.show(state.palettes[page]!, revision: state.revision) { _ in }
        }
        func open(_ pair: [CGEvent]) {
            precondition(tap.filter(.keyDown, pair[0]) && panel.drawForMeasurement())
        }
        func close(_ pair: [CGEvent]) {
            panel.hide()
            precondition(tap.filter(.keyUp, pair[1]))
            tap.dismissPage()
        }
        measure("firstOpen", 1, after: { close(leader) }, body: { open(leader) })
        measure("reopen", 60, after: { close(leader) }, body: { open(leader) })
        var current = leader
        var useOther = false
        measure(
            "alternate", 60, after: { close(current) },
            body: {
                useOther.toggle()
                current = useOther ? other : leader
                open(current)
            })
        var hit = -1
        tap.onTrigger = { hit = $0 }
        measure("direct", 200, batch: 100) {
            route(direct)
            precondition(hit == 14)
            hit = -1
        }
        measure("sequence", 200, batch: 100) {
            route(leader)
            precondition(hit == Router.page)
            route(letter)
            precondition(hit == 0)
            hit = -1
        }
        try measure("decodeAndCompile", 30) {
            let copy = try Snapshot(data)
            precondition(copy.palettes.count == 3 && copy.revision == state.revision)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        print(String(decoding: try encoder.encode(results), as: UTF8.self))
    }
}
