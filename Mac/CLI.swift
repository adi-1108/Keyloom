import AppKit
import Foundation

/// All commands are local, bounded and non-interactive. There is no control socket.
enum CLI {
    static let help = """
        keyloom capabilities | status | doctor | keys | devices | snapshot | export | schema
        keyloom pause | stop | start --expect REVISION | run ID --expect REVISION --app FRONT_BUNDLE_ID
        keyloom live-check (with session control enabled, paused and Diagnostics open)
        keyloom validate FILE | apply FILE --expect REVISION
        keyloom upsert FILE --expect REVISION | enable ID | disable ID | remove ID (all require --expect REVISION)
        keyloom plan ID | simulate SHORTCUT [APP_BUNDLE_ID] | simulate KEY --device VENDOR:PRODUCT [APP_BUNDLE_ID]
        Use simulate "f13 a" APP_BUNDLE_ID for a palette sequence.
        Use - for JSON on stdin. Plan and simulate never send input.
        Read snapshot for the library and its revision together. Edit a copy, validate, then apply with that revision.
        """
    static func emit<T: Encodable>(_ object: T, to destination: FileHandle = .standardOutput) throws {
        var data = try Store.encode(object)
        data.append(10)
        try destination.write(contentsOf: data)
    }
    static func readData(_ source: String) throws -> Data {
        if source == "-" { return try Store.read(.standardInput) }
        let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: source))
        defer { try? file.close() }
        return try Store.read(file)
    }
    static func run(_ args: [String]) -> Int32 {
        let store = Store(
            directory: ProcessInfo.processInfo.environment["KEYLOOM_HOME"].map {
                URL(fileURLWithPath: $0, isDirectory: true)
            })
        do {
            switch (args.first ?? "", args.count) {
            case ("--help", _), ("help", _), ("-h", _): print(help)
            case ("capabilities", 1):
                struct Capabilities: Encodable {
                    let protocolVersion = 1
                    let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                    let commands = [
                        "capabilities", "status", "doctor", "snapshot", "export", "schema", "keys", "devices", "plan",
                        "simulate", "validate", "apply", "upsert", "enable", "disable", "remove", "pause", "start",
                        "stop", "run", "live-check",
                    ]
                    let sessionOnly = ["pause", "start", "stop", "run", "live-check"]
                    let isolated: Bool
                    let liveControl: Bool
                }
                try emit(
                    Capabilities(
                        isolated: ProcessInfo.processInfo.environment["KEYLOOM_HOME"] != nil,
                        liveControl: LiveStatus.current()?.agentControl == true))
            case ("snapshot", 1):
                struct Read: Encodable {
                    let revision: String
                    let library: Library
                }
                let state = try store.load()
                try emit(Read(revision: state.revision, library: state.library))
            case (let word, _) where ["start", "pause", "run", "stop", "live-check", "--live-check"].contains(word):
                try emit(AgentPort.request(args))
            case ("schema", 1):
                guard let url = Bundle.main.url(forResource: "rules.schema", withExtension: "json") else {
                    throw Problem("Missing rules.schema.json")
                }
                try FileHandle.standardOutput.write(contentsOf: Data(contentsOf: url))
            case ("keys", 1): try emit(Engine.keys)
            case ("devices", 1): try emit(Hardware.devices())
            case ("export", 1): try emit(store.load().library)
            case ("doctor", 1):
                try emit(Doctor(snapshot: try store.load(), live: LiveStatus.current(), keyboards: Hardware.devices()))
            case ("status", 1):
                struct Status: Encodable {
                    let version, count, enabled: Int
                    let revision, path: String
                    let appRunning: Bool
                    let connectedKeyboards: Int
                    let live: LiveStatus?
                }
                let state = try store.load()
                let library = state.library
                let processes = AgentPort.applications
                let isolated = ProcessInfo.processInfo.environment["KEYLOOM_HOME"] != nil
                let live = LiveStatus.current()
                try emit(
                    Status(
                        version: library.version, count: library.rules.count,
                        enabled: library.rules.filter(\.enabled).count,
                        revision: state.revision, path: store.path.path, appRunning: !isolated && !processes.isEmpty,
                        connectedKeyboards: Hardware.devices().count, live: live))
            case ("validate", 2):
                let library = try Engine.parse(readData(args[1]))
                _ = try Snapshot(Store.encode(library), decoded: library)
                try emit(["valid": true])
            case (let command, 4)
            where ["apply", "upsert", "enable", "disable", "remove"].contains(command) && args[2] == "--expect":
                var library: Library
                if command == "apply" {
                    library = try Engine.parse(readData(args[1]))
                } else {
                    let current = try store.load()
                    guard current.revision == args[3] else {
                        throw Problem("Revision changed. Refresh before editing.")
                    }
                    library = current.library
                    if command == "upsert" {
                        let rule = try JSONDecoder().decode(Rule.self, from: readData(args[1]))
                        if let i = library.rules.firstIndex(where: { $0.id == rule.id }) {
                            library.rules[i] = rule
                        } else {
                            library.rules.append(rule)
                        }
                    } else {
                        guard let i = library.rules.firstIndex(where: { $0.id == args[1] }) else {
                            throw Problem("Rule ID not found.")
                        }
                        if command == "remove" {
                            library.rules.remove(at: i)
                        } else {
                            library.rules[i].enabled = command == "enable"
                        }
                    }
                }
                let state = try store.save(library, expecting: args[3])
                struct Result: Encodable {
                    let saved: Bool
                    let revision: String
                }
                try emit(Result(saved: true, revision: state.revision))
            case ("plan", 2):
                let state = try store.load()
                guard let item = state.plan.first(where: { $0.id == args[1] }) else {
                    throw Problem("Rule ID not found.")
                }
                try emit(item)
            case ("simulate", 4) where args[2] == "--device", ("simulate", 5) where args[2] == "--device":
                let device = args[3]
                let parts = device.components(separatedBy: ":")
                guard parts.count == 2, parts.allSatisfy({ s in UInt16(s).map { String($0) == s } == true }),
                    Engine.keys.contains(where: { $0.name == args[1] })
                else {
                    throw Problem("Use a key from ‘keys’ and a decimal device ID from ‘devices’.")
                }
                let state = try store.load()
                let rule = state.library.rules.first {
                    $0.enabled && $0.remap && $0.trigger == args[1] && ($0.device.isEmpty || $0.device == device)
                        && ($0.scope.isEmpty || (args.count == 5 && $0.scope == args[4]))
                }
                struct Remap: Encodable {
                    let matched: Bool
                    let id, name, target, hold: String?
                    let holdMS: Int?
                }
                try emit(
                    Remap(
                        matched: rule != nil, id: rule?.id, name: rule?.name, target: rule?.target, hold: rule?.hold,
                        holdMS: rule?.holdMS))
            case ("simulate", 2), ("simulate", 3):
                let parts = args[1].components(separatedBy: " ")
                guard parts.count <= 2,
                    let input: Chord = try? Engine.invoke(parts[0] == "insert" ? 4 : 3, Data(parts[0].utf8))
                else {
                    throw Problem("Use a shortcut like ctrl+opt+n, or simulate a key with --device VENDOR:PRODUCT.")
                }
                let state = try store.load()
                let router = Router()
                router.install(state.library, state.plan, scope: args.count == 3 ? args[2] : "")
                var hit = router.route(input.code, input.flags, 0)
                if parts.count == 2 {
                    guard let next: Chord = try? Engine.invoke(4, Data(parts[1].utf8)) else {
                        throw Problem("Invalid second key.")
                    }
                    hit = hit > Router.page && hit < Router.replay ? router.route(next.code, next.flags, 0) : 0
                }
                if hit > Router.replay {
                    let rule = state.library.rules[hit - Router.replay - 1]
                    struct Playback: Encodable {
                        let matched: Bool
                        let id, name, operation: String
                    }
                    try emit(Playback(matched: true, id: rule.id, name: rule.name, operation: "replay"))
                    return 0
                }
                if hit > Router.page {
                    let group = state.library.rules[hit - Router.page - 1]
                    struct Page: Encodable {
                        let matched: Bool
                        let group: String
                        let members: [String]
                    }
                    let members = state.library.rules.filter {
                        $0.enabled && $0.leader == group.leader && $0.scope == group.scope
                    }
                    try emit(Page(matched: true, group: group.group, members: members.map(\.id)))
                    return 0
                }
                if hit == Router.page { hit = 0 }
                struct Match: Encodable {
                    let matched: Bool
                    let id, name: String?
                    let steps: [Step]?
                }
                let rule = hit > 0 ? state.library.rules[hit - 1] : nil
                try emit(
                    Match(
                        matched: hit > 0, id: rule?.id, name: rule?.name,
                        steps: hit > 0 ? state.plan[hit - 1].steps : nil))
            default: throw Problem(help)
            }
            return 0
        } catch {
            struct Failure: Encodable {
                let error: String
                let ruleId: String?
                let step: Int?
                let conflictId: String?
            }
            if args.first == "doctor" {
                try? emit(
                    ["error": "The saved library is invalid or unreadable. Review it locally with validate."],
                    to: .standardError)
                return 1
            }
            let problem = error as? Problem
            try? emit(
                Failure(
                    error: error.localizedDescription, ruleId: problem?.ruleId, step: problem?.step,
                    conflictId: problem?.conflictId), to: .standardError)
            return 1
        }
    }
}
