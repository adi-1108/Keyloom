import AppKit

/// Runs from a uniquely identified test bundle. Never enable a real rule or touch the system clipboard.
@main @MainActor
enum SessionChecks {
    static func memoryChecks(_ model: AppModel) throws {
        let revision = model.snapshot?.revision
        model.agentControl = true
        model.new(false)
        let draft = model.draft?.id
        let palette = Palette()
        let requested = DispatchSemaphore(value: 0)
        let critical = DispatchSemaphore(value: 0)
        let backend = MemoryBackend(
            purgeableBytes: { 128 * 1024 * 1024 },
            isCritical: { critical.wait(timeout: .now()) == .success },
            releaseVolatile: {
                precondition(!Thread.isMainThread)
                requested.signal()
                return KERN_SUCCESS
            })
        let cleanup = MemoryCleanup(palette: palette, backend: backend)
        func settle(_ cleanup: MemoryCleanup) throws {
            let deadline = Date().addingTimeInterval(3)
            while cleanup.busy && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            guard !cleanup.busy else { throw Problem("Memory cleanup timeout.") }
        }
        precondition(model.memoryCleanup.scope == .keyloom)
        model.memoryCleanup.respond(to: .warning)
        try settle(model.memoryCleanup)
        precondition(model.agentControl && model.draft?.id == draft && model.snapshot?.revision == revision)
        model.memoryCleanup.respond(to: .normal)
        cleanup.respond(to: .critical)
        try settle(cleanup)
        precondition(palette.conserveMemory && requested.wait(timeout: .now()) == .timedOut)
        cleanup.respond(to: .normal)
        precondition(!palette.conserveMemory)
        cleanup.scope = .off
        cleanup.respond(to: .critical)
        precondition(!cleanup.busy && !palette.conserveMemory)
        cleanup.scope = .mac
        critical.signal()
        cleanup.respond(to: .warning)
        try settle(cleanup)
        precondition(critical.wait(timeout: .now()) == .success)
        // The warning cleared by the time the worker ran. No request or cooldown.
        cleanup.respond(to: .critical)
        try settle(cleanup)
        precondition(requested.wait(timeout: .now()) == .timedOut && !cleanup.requestFailed)
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let pending = MemoryCleanup(
            palette: palette,
            backend: MemoryBackend(
                purgeableBytes: backend.purgeableBytes,
                isCritical: {
                    entered.signal()
                    return resume.wait(timeout: .now() + 3) == .success
                }, releaseVolatile: backend.releaseVolatile))
        pending.respond(to: .critical)
        precondition(entered.wait(timeout: .now() + 3) == .success)
        pending.respond(to: .warning)
        resume.signal()
        try settle(pending)
        precondition(requested.wait(timeout: .now()) == .timedOut)
        critical.signal()
        cleanup.respond(to: .critical)
        try settle(cleanup)
        precondition(requested.wait(timeout: .now()) == .success)
        let next = MemoryCleanup(palette: palette, backend: backend)
        precondition(next.scope == .mac)
        critical.signal()
        next.respond(to: .critical)
        try settle(next)
        precondition(requested.wait(timeout: .now()) == .timedOut)
        model.agentControl = false
        model.draft = nil
        print("Memory scope, pressure recovery, worker and cross-session cooldown passed")
    }

    static func main() throws {
        umask(0o077)
        _ = blood_thread_enter()
        defer { blood_thread_leave() }
        guard AgentPort.bundleID.hasPrefix("org.keyloom.fixture."),
            ProcessInfo.processInfo.environment["KEYLOOM_HOME"] == nil
        else {
            throw Problem("Use the dedicated session test bundle.")
        }
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "client" {
            exit(CLI.run(Array(args.dropFirst())))
        }
        if args.isEmpty || args == ["icons"] {
            let hosts = ["magnific.com", "flow.google.com", "next.frame.io", "github.com", "example.org"]
            var symbols = Set<String>()
            for host in hosts {
                let site = Action(kind: "url", value: "https://" + host + "/?q=example")
                let icon = ActionIcon(action: site).symbol.0
                precondition(
                    symbols.insert(icon).inserted
                        && NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil)
                let entry = Rule(name: "Web", actions: [.make("wait"), site])
                precondition(CommandChoice.macro(entry) {}.action == site)
            }
            print("Website symbols are distinct and available for the palette and search")
            if args == ["icons"] { return }
        }
        var action = Rule.examples[0]
        guard (try? action.withPalette(true)) == nil else { throw Problem("Accepted a missing palette shortcut.") }
        action.leader = "f16"
        precondition((try? action.withPalette(false))?.leader == "" && action.leader == "f16")
        action.trigger = ""
        let click = try action.withPalette(true)
        _ = try Engine.compile(Library(rules: [click]))
        let choice = CommandChoice.macro(click) {}
        precondition(choice.leader == "f16" && choice.shortcut.isEmpty)
        action.alternates = ["n"]
        let alias = CommandChoice.macro(action) {}
        precondition(alias.shortcut == "n" && alias.matches("f16 n") && alias.matches("quick"))
        var test = MouseProgress(assigned: [1, 2])
        test.receive(1, false)
        test.receive(3, true)
        precondition(test.completed == 0)
        for _ in 0...1 {
            test.receive(1, true)
            test.receive(1, false)
        }
        test.receive(2, true)
        precondition(test.completed == 1 && !test.done)
        test.receive(2, false)
        precondition(test.done && test.completed == 2)
        if args == ["mouse"] {
            print("Button press/release counting, duplicate and unassigned inputs passed")
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = Store(directory: dir)
        let model = AppModel(store: store)
        guard let snapshot = model.snapshot, model.enabled == 0, !model.canPause else {
            throw Problem("Unexpected fixture.")
        }
        if args.isEmpty || args == ["memory"] {
            try memoryChecks(model)
            if args == ["memory"] {
                try model.close()
                return
            }
        }
        if args.isEmpty || args == ["idle"] {
            precondition(model.canRestartInMenuBar)
            model.agentControl = true
            precondition(!model.canRestartInMenuBar)
            model.agentControl = false
            model.new(false)
            precondition(!model.canRestartInMenuBar)
            model.draft = nil
            model.activateWindow()
            precondition(!model.canAutoRestart)
            model.select(.diagnostics)
            precondition(model.diagnosis != nil)
            model.libraryClosed()
            precondition(model.diagnosis == nil && model.devices.isEmpty && model.canAutoRestart)
            model.agentControl = true
            precondition(!model.canAutoRestart)
            model.agentControl = false
            model.new(false)
            precondition(!model.canAutoRestart)
            model.draft = nil
            let oldClose = model.libraryGeneration
            model.activateWindow()
            precondition(!model.canAutoRestart && oldClose != model.libraryGeneration)
            model.libraryClosed()
            precondition(model.canAutoRestart && oldClose != model.libraryGeneration)
            model.liveCheck.changed?()
            precondition(model.diagnosis == nil && model.section == .diagnostics)
            model.activateWindow()
            precondition(model.diagnosis != nil && model.canRestartInMenuBar)
            model.select(.all)
            model.libraryClosed()
            precondition(model.snapshot?.revision == snapshot.revision)
            print("Idle teardown, diagnostics restoration, draft and session guards passed")
            if args == ["idle"] {
                try model.close()
                return
            }
        }
        let revision = snapshot.revision
        func request(_ words: [String], accept: Bool = true) throws -> [String: Any] {
            let cli = Process()
            let output = Pipe()
            cli.executableURL = Bundle.main.executableURL
            cli.arguments = ["client"] + words
            cli.standardOutput = output
            cli.standardError = output
            try cli.run()
            let end = Date().addingTimeInterval(5)
            while cli.isRunning && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            guard !cli.isRunning else {
                cli.terminate()
                throw Problem("Session reply timeout.")
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            guard (cli.terminationStatus == 0) == accept,
                let doc = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                throw Problem("Unexpected reply to \(words[0]): \(String(decoding:data,as:UTF8.self))")
            }
            return doc
        }
        let denied = try request(["stop"], accept: false)
        precondition((denied["error"] as? String)?.contains("agent control") == true)
        if args == ["guard"] {
            try model.close()
            print("Session default-deny passed")
            return
        }
        model.agentControl = true
        for cmd in ["pause", "stop"] {
            let reply = try request([cmd])
            precondition(reply["accepted"] as? Bool == true)
        }
        _ = try request(["start", "--expect", "stale"], accept: false)
        _ = try request(["start", "--expect", revision], accept: false)
        _ = try request(["run", "open-calendar", "--expect", revision, "--app", "com.apple.finder"], accept: false)
        _ = try request(["live-check"], accept: false)
        model.agentControl = false
        _ = try request(["pause"], accept: false)
        precondition(!model.canPause && model.enabled == 0)
        print("Cross-process opt-in, pause, stop, stale start, disabled rule, focus and revocation passed")
        model.select(.app, app: "com.apple.mail")
        model.new(false)
        precondition(model.draft?.rule.scope == "com.apple.mail")
        model.copy(Rule.templates[0])
        var rule = model.draft!.rule
        precondition(rule.id != Rule.templates[0].id && !rule.enabled)
        model.draft = nil
        try model.save(rule, revision: revision)
        let before = rule
        rule.name = "Safe fixture"
        try model.save(rule, revision: model.snapshot!.revision, original: before)
        do {
            try model.save(before, revision: revision, original: before)
            throw Problem("Stale save allowed.")
        } catch let error as Problem where error.message.contains("elsewhere") {}
        let group = SmartGroup(name: "Fixture", query: rule.name, enabled: false)
        try model.updateGroups([group])
        model.select(.smart, app: group.id)
        precondition(model.matching(.smart) == [rule] && model.groupCounts[group.id] == 1)
        model.remove(rule)
        precondition(model.groupCounts[group.id] == 0 && model.rules == Rule.examples)
        try model.updateGroups([])
        let sample = Clip(name: "Example", payload: ["public.utf8-plain-text": Data("safe".utf8)])
        try model.clips.save(sample, as: sample.name)
        let saved = try model.clips.saved()
        precondition(saved == [sample])
        try model.clips.forget(sample)
        let empty = try model.clips.saved()
        precondition(empty.isEmpty)
        let state = AccessState(accessibility: true, input: "granted", screen: false, posting: false)
        precondition(!state.allows(.accessibility) && state.allows(.input) && !state.allows(.screen))
        precondition(state.label(.accessibility) == "Cannot send keys")
        try model.close()
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        precondition(
            Set(files) == Set(["rules.json", "rules.previous.json", ".lock", "smart-groups.json", "saved-clips.json"]))
        print(
            "Scoped new, template, create, update, stale edit, smart count, remove, saved clips, permission states and disk inventory passed"
        )
    }
}
