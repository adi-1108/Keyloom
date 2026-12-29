import AppKit
import SwiftUI

/// Render the app's real views with an isolated sample library and no keyboard hooks.
@MainActor
enum CaptureWindows {
    static func write(_ folder: String) throws {
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .aqua)
        let sample = AppModel(store: Store(directory: root.appendingPathComponent("fixture")), isolated: true)
        if ProcessInfo.processInfo.environment["KEYLOOM_MEMORY_ONLY"] != nil {
            try PanelChecks.gallery(writeImage)
            sample.select(.settings)
            let window = AppDelegate.makeWindow(sample)
            window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
            window.orderBack(nil)
            defer { window.close() }
            for scope in [MemoryCleanup.Scope.keyloom, .mac] {
                sample.memoryCleanup.scope = scope
                app.appearance = NSAppearance(named: scope == .mac ? .darkAqua : .aqua)
                window.contentView = NSHostingView(rootView: HomeView(model: sample))
                window.setContentSize(NSSize(width: scope == .mac ? 820 : 1130, height: scope == .mac ? 560 : 720))
                try writeImage(window.contentView!, scope == .mac ? "memory-mac" : "memory-keyloom")
            }
            return
        }
        let editorsOnly = ProcessInfo.processInfo.environment["KEYLOOM_EDITOR_ONLY"] != nil
        if editorsOnly {
            try PanelChecks.captureEditors(sample, writeImage)
            return
        }
        guard sample.rules.first?.matches("Notes") == true, sample.rules.first?.matches("⌃") == true,
            sample.rules.first?.matches("control option n") == true, shortcutLabel("cmd+shift+k") == "⇧⌘K"
        else {
            throw Problem("Shortcut or app search did not match.")
        }
        _ = try Engine.compile(Library(rules: Rule.templates))
        let smart = SmartGroup(
            name: "Mail items", query: "sign", kind: "macros", apps: ["com.apple.mail", "com.apple.Notes"])
        precondition(sample.rules.filter(smart.matches).map(\.id) == ["sign-off"])
        let missing = SmartGroup(name: "Broken", enabled: true, missing: true)
        var broken = Rule.examples[0]
        broken.enabled = true
        broken.scope = "test.keyloom.Missing"
        precondition(missing.matches(broken))
        let fixed = Library(rules: [broken]).retargeting(broken.scope, to: "com.apple.finder")
        precondition(!missing.matches(fixed.rules[0]))
        let folder = Store(directory: root.appendingPathComponent("smart-test"))
        try SmartGroup.save([smart], store: folder)
        let restored = try SmartGroup.load(store: folder)
        precondition(restored == [smart] && !FileManager.default.fileExists(atPath: folder.path.path))
        print("Smart group persistence, relinking and isolation passed")
        let model =
            ProcessInfo.processInfo.environment["KEYLOOM_CAPTURE_LIBRARY"].map {
                AppModel(store: Store(directory: URL(fileURLWithPath: $0)), isolated: true)
            } ?? sample
        guard model.attention == nil else { throw Problem(model.attention!) }
        let grouped = RuleGroup.sections(model.rules, filter: .any, query: "")
        precondition(grouped.flatMap(\.members).count == model.rules.count)
        precondition(
            RuleGroup.sections(model.rules, filter: .enabled, query: "").flatMap(\.members).count == model.enabled)
        precondition(RuleGroup.sections(model.rules, filter: .any, query: "unmatched 1234 test").isEmpty)
        let window = AppDelegate.makeWindow(model)
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.orderBack(nil)

        func writeImage(_ view: NSView, _ id: String) throws {
            view.layoutSubtreeIfNeeded()
            view.window?.displayIfNeeded()
            let frame = view.bounds
            guard let rep = view.bitmapImageRepForCachingDisplay(in: frame) else {
                throw Problem("Screenshot unavailable.")
            }
            view.cacheDisplay(in: frame, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { throw Problem("No PNG.") }
            try data.write(to: root.appendingPathComponent(id + ".png"))
            print(id, frame.size)
        }
        let snapshot = writeImage
        try snapshot(window.contentView!, "library")
        if model !== sample {
            func findTable(_ view: NSView) -> NSTableView? {
                if let table = view as? NSTableView { return table }
                for child in view.subviews { if let t = findTable(child) { return t } }
                return nil
            }
            guard let list = findTable(window.contentView!), list.numberOfRows >= model.rules.count else {
                throw Problem("Library rows missing")
            }
            let last = list.numberOfRows - 1
            list.scrollRowToVisible(last)
            list.selectRowIndexes(IndexSet(integer: last), byExtendingSelection: false)
            window.contentView?.layoutSubtreeIfNeeded()
            guard NSLocationInRange(last, list.rows(in: list.visibleRect)) else {
                throw Problem("Bottom row not reachable")
            }
            guard list.selectedRow == last,
                !list.floatsGroupRows || list.rowView(atRow: last, makeIfNecessary: false)?.isGroupRowStyle != true
            else { throw Problem("Last row was not selected.") }
            print("Reachable rows including section headers", list.numberOfRows)
            try snapshot(window.contentView!, "bottom")
            try CommandPanel().checkSelection()
            print("Native selection, filtering and query passed")
            if ProcessInfo.processInfo.environment["KEYLOOM_SCROLL_ONLY"] != nil {
                window.close()
                return
            }
            func captureLibrary(_ name: String, _ width: CGFloat = 1130, _ height: CGFloat = 720) throws {
                window.contentView = NSHostingView(rootView: HomeView(model: model))
                window.setContentSize(NSSize(width: width, height: height))
                try snapshot(window.contentView!, name)
            }
            if let scoped = model.rules.first(where: { !$0.scope.isEmpty }) {
                model.select(.app, app: scoped.scope)
                model.selectedID = model.matching(.app).last?.id
                try captureLibrary("app")
                model.search = "a query with no results 123"
                try captureLibrary("empty", 820, 560)
            }
            model.diagnosis = Doctor(snapshot: model.snapshot!, live: nil, keyboards: Hardware.devices())
            model.select(.diagnostics)
            try captureLibrary("diagnostics")
            model.groups = [missing, SmartGroup(name: "Editing", action: "dragFrom")]
            model.select(.smart, app: model.groups[1].id)
            try captureLibrary("smart")
            let editing = NSHostingView(rootView: GroupEditor(model: model, draft: model.groups[1]))
            window.contentView = editing
            window.setContentSize(editing.fittingSize)
            try snapshot(editing, "group-edit")
            if let i = model.rules.firstIndex(where: { $0.actions.contains(where: \.pointerAction) }),
                let plan = model.snapshot?.plan[i]
            {
                let debugger = DebugSession(rule: model.rules[i], plan: plan, canStep: true)
                let debug = NSHostingView(rootView: DebuggerView(session: debugger))
                window.contentView = debug
                window.setContentSize(debug.fittingSize)
                try snapshot(debug, "debugger")
            }
            model.select(.templates)
            try captureLibrary("templates")
            model.select(.remaps)
            try captureLibrary("remaps", 820, 560)
            model.select(.global)
            try captureLibrary("global")
        }
        for (i, name) in [(0, "macro"), (1, "remap")] {
            var rule = Rule.examples[i]
            if i == 1 {
                rule.device = "123:456"
                rule.hold = "leftShift"
                rule.holdMS = 250
            }
            let draft = Draft(rule: rule, revision: "", original: Rule.examples[i])
            let sheet = NSHostingView(rootView: Editor(model: model, draft: draft).ignoresSafeArea())
            let s = sheet.fittingSize
            window.contentView = sheet
            window.setContentSize(s)
            try snapshot(sheet, name)
        }
        if model === sample {
            try PanelChecks.gallery(snapshot)
            try PanelChecks.captureEditors(sample, snapshot)
            try CommandPanel().checkSelection()
            print("Palette reuse, placement and command search passed")
        }
        model.select(.settings)
        window.contentView = NSHostingView(rootView: HomeView(model: model))
        window.setContentSize(NSSize(width: 820, height: 560))
        try snapshot(window.contentView!, "settings")
        for kind in AccessKind.allCases {
            let guide = NSHostingView(rootView: AccessGuide(model: model, kind: kind))
            window.contentView = guide
            window.setContentSize(guide.fittingSize)
            try snapshot(guide, "setup-" + kind.rawValue.replacingOccurrences(of: " ", with: "-"))
        }
        app.appearance = NSAppearance(named: .darkAqua)
        model.select(.all)
        window.contentView = NSHostingView(rootView: HomeView(model: model))
        try snapshot(window.contentView!, "compact-dark")
        window.close()
    }
}
