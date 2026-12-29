import AppKit
import CryptoKit
import Darwin
import Foundation

struct Problem: LocalizedError {
    var message: String
    var ruleId: String?
    var step: Int?
    var conflictId: String?
    init(_ message: String, ruleId: String? = nil, step: Int? = nil, conflictId: String? = nil) {
        self.message = message
        self.ruleId = ruleId
        self.step = step
        self.conflictId = conflictId
    }
    var errorDescription: String? { message }
}

struct Key: Codable, Identifiable {
    let name: String
    let code: Int
    let usage: Int
    var id: String { name }
    var modifier: Bool { usage >= 224 || name == "caps" }
    var label: String { display(name) }
    var function: Bool { (58...69).contains(usage) || (104...111).contains(usage) }
}

let keyLabels = [
    "cmd": "⌘", "ctrl": "⌃", "opt": "⌥", "shift": "⇧", "caps": "Caps Lock",
    "leftCmd": "Left Command", "rightCmd": "Right Command", "leftOpt": "Left Option",
    "rightOpt": "Right Option", "leftShift": "Left Shift", "rightShift": "Right Shift",
    "leftCtrl": "Left Control", "rightCtrl": "Right Control", "escape": "Esc",
    "left": "←", "right": "→", "up": "↑", "down": "↓", "return": "Return",
    "minus": "−", "equal": "=", "comma": ",", "period": ".", "slash": "/", "grave": "`",
    "backslash": "\\", "quote": "'", "semicolon": ";", "leftBracket": "[", "rightBracket": "]",
    "forwardDelete": "Forward Delete", "pageUp": "Page Up", "pageDown": "Page Down", "iso": "ISO §",
]

func display(_ part: String) -> String {
    if let label = keyLabels[part] { return label }
    if part.hasPrefix("button") { return "Mouse " + part.dropFirst(6) }
    if part.hasPrefix("keypad") { return "Keypad " + part.dropFirst(6) }
    return part.capitalized
}

struct Action: Codable, Equatable {
    var kind: String
    var value: String
    static let types = [
        "app", "url", "text", "key", "wait", "clipboard", "previous", "findMacro", "webSearch", "history", "savedClips",
        "quick", "switchApp", "switchWindow",
    ]
    static func make(_ kind: String) -> Action {
        Action(
            kind: kind,
            value: ["quick": "opt+f1", "wait": "300", "app": "com.apple.Notes", "url": "https://"][kind] ?? "")
    }
    var title: String {
        [
            "app": "Open app", "url": "Open website", "text": "Type text", "key": "Press keys", "wait": "Wait",
            "previous": "Last application", "findMacro": "Find a macro", "history": "Clipboard history",
            "savedClips": "Saved clips", "switchApp": "Switch app", "switchWindow": "Switch window",
            "webSearch": "Search Google", "quick": "Record keys", "clickAt": "Click position",
            "imageClick": "Find and click", "dragFrom": "Drag to cursor", "filter": "Clipboard filter",
            "chrome": "Open in Chrome", "clipboard": "Set clipboard",
        ][kind]
            ?? kind
    }
    var icon: String {
        [
            "app": "macwindow", "url": "globe", "text": "text.cursor", "key": "command", "wait": "clock",
            "quick": "record.circle", "webSearch": "magnifyingglass", "history": "list.clipboard", "savedClips": "pin",
            "findMacro": "text.magnifyingglass", "switchApp": "square.grid.2x2",
            "switchWindow": "macwindow.on.rectangle", "imageClick": "viewfinder", "dragFrom": "cursorarrow.motionlines",
            "clickAt": "cursorarrow.click", "previous": "arrow.uturn.backward", "clipboard": "clipboard",
            "filter": "textformat", "chrome": "globe",
        ][kind] ?? "bolt"
    }
}

struct Rule: Codable, Equatable, Identifiable {
    var id = UUID().uuidString.lowercased()
    var name = ""
    var enabled = false
    var kind = "macro"
    var trigger = ""
    var scope = ""
    var actions: [Action] = []
    var target = ""
    var device = ""
    var leader = ""
    var group = ""
    var columns = 2
    var alternates: [String] = []
    var menu = false
    var hold = ""
    var holdMS = 0
    var remap: Bool { kind == "remap" }

    static func blank(remap: Bool) -> Rule {
        remap ? Rule(kind: "remap", trigger: "caps", target: "escape") : Rule(actions: [.make("app")])
    }
    static let examples = [
        Rule(
            id: "quick-note", name: "Quick note", trigger: "ctrl+opt+n",
            actions: [
                .make("app"), Action(kind: "wait", value: "400"), Action(kind: "key", value: "cmd+n"),
            ]),
        Rule(id: "caps-escape", name: "Caps Lock to Escape", kind: "remap", trigger: "caps", target: "escape"),
        Rule(
            id: "open-calendar", name: "Open Calendar", trigger: "ctrl+opt+c",
            actions: [Action(kind: "app", value: "com.apple.iCal")]),
        Rule(
            id: "sign-off", name: "Email sign-off", trigger: "ctrl+opt+s", scope: "com.apple.mail",
            actions: [Action(kind: "text", value: "Best regards,\n")]),
        Rule(id: "right-option", name: "Right Option to Return", kind: "remap", trigger: "rightOpt", target: "return"),
        Rule(
            id: "new-tab", name: "New Safari tab", trigger: "ctrl+opt+t", scope: "com.apple.Safari",
            actions: [Action(kind: "key", value: "cmd+t")]),
    ]
    static let templates = [
        Rule(
            id: "spotlight", name: "Open Spotlight", trigger: "f13", actions: [Action(kind: "key", value: "cmd+space")]),
        Rule(
            id: "calendar-and-mail", name: "Start my day", trigger: "ctrl+opt+d",
            actions: [
                Action(kind: "app", value: "com.apple.iCal"), Action(kind: "app", value: "com.apple.mail"),
            ]),
        Rule(
            id: "search-web", name: "Search the web", trigger: "ctrl+opt+g",
            actions: [
                Action(kind: "url", value: "https://www.google.com/")
            ]),
        Rule(id: "move-home", name: "Right Command to Home", kind: "remap", trigger: "rightCmd", target: "home"),
        Rule(id: "forward", name: "F12 to Forward Delete", kind: "remap", trigger: "f12", target: "forwardDelete"),
        Rule(
            id: "thanks", name: "Quick thank you", trigger: "ctrl+opt+y",
            actions: [
                Action(kind: "text", value: "Thanks for sending this over. I’ll take a look and get back to you.")
            ]),
    ]
}

struct Library: Codable, Equatable {
    var version = 1
    var rules: [Rule] = Rule.examples

    func retargeting(_ original: String, to replacement: String) -> Library {
        var copy = self
        guard !original.isEmpty, !replacement.isEmpty else { return self }
        for i in copy.rules.indices {
            if copy.rules[i].scope == original { copy.rules[i].scope = replacement }
            for j in copy.rules[i].actions.indices
            where copy.rules[i].actions[j].kind == "app" && copy.rules[i].actions[j].value == original {
                copy.rules[i].actions[j].value = replacement
            }
        }
        return copy
    }
}

// Reject typos at every level while keeping the agent format compact.
private struct Field: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

extension Decoder {
    fileprivate func fields(_ allowed: [String]) throws -> KeyedDecodingContainer<Field> {
        let object = try container(keyedBy: Field.self)
        if let unknown = object.allKeys.first(where: { !allowed.contains($0.stringValue) }) {
            throw Problem("Unknown field ‘\(unknown.stringValue.prefix(72))’. Check the rule schema.")
        }
        return object
    }
}

extension KeyedDecodingContainer where Key == Field {
    fileprivate func field<T: Decodable>(_ name: String, default value: T? = nil) throws -> T {
        let key = Field(stringValue: name)
        if !contains(key), let value { return value }
        return try decode(T.self, forKey: key)
    }
}

extension Library {
    init(from decoder: Decoder) throws {
        let object = try decoder.fields(["version", "rules"])
        version = try object.field("version")
        rules = try object.field("rules")
    }
}

extension Rule {
    init(from decoder: Decoder) throws {
        let object = try decoder.fields([
            "id", "name", "kind", "enabled", "trigger", "scope", "target", "device", "actions", "leader", "group",
            "columns", "alternates", "menu", "hold", "holdMS",
        ])
        id = try object.field("id")
        name = try object.field("name")
        kind = try object.field("kind")
        trigger = try object.field("trigger")
        enabled = try object.field("enabled", default: false)
        scope = try object.field("scope", default: "")
        target = try object.field("target", default: "")
        device = try object.field("device", default: "")
        leader = try object.field("leader", default: "")
        group = try object.field("group", default: "")
        columns = try object.field("columns", default: 2)
        alternates = try object.field("alternates", default: [])
        hold = try object.field("hold", default: "")
        holdMS = try object.field("holdMS", default: 0)
        menu = try object.field("menu", default: false)
        actions = try object.field("actions", default: [])
    }
}

extension Action {
    init(from decoder: Decoder) throws {
        let object = try decoder.fields(["kind", "value"])
        kind = try object.field("kind")
        value = try object.field("value")
    }
}

struct Step: Codable {
    let op, value: String
    let code, flags, delay: Int
}

struct Compiled: Codable {
    let id: String
    let slot, prefix, play: Int
    let paletteOwner, featureStep: Int
    let aliases: [Int]
    let source, destination: UInt64
    let steps: [Step]
    var heldDestination: UInt64 = 0
    var holdMS: Int = 0
}

struct Plan: Decodable {
    let error: String
    let ruleId, conflictId: String
    let step: Int
    let bindings: [Compiled]
}

struct Chord: Decodable {
    let flags, code: UInt64
}

enum Engine {
    static let limit = 1_048_576
    static let keys: [Key] = (try? invoke(0, Data())) ?? []
    static let byCode = Dictionary(uniqueKeysWithValues: keys.map { ($0.code, $0) })
    static func invoke<T: Decodable>(_ operation: UInt64, _ data: Data) throws -> T {
        guard data.count <= limit else { throw Problem("The library exceeds 1 MiB.") }
        var bytes = [UInt8](repeating: 0, count: max(8192, data.count * 2))
        for _ in 0...1 {
            let size = bytes.count
            let length = data.withUnsafeBytes { raw in
                kl_process(operation, raw.bindMemory(to: UInt8.self).baseAddress, raw.count, &bytes, size)
            }
            guard blood_last_trap_code() == 0, length > 0, length <= 8 * limit else {
                throw Problem("The Blood engine could not process this input.")
            }
            if length <= size {
                return try JSONDecoder().decode(T.self, from: Data(bytes.prefix(Int(length))))
            }
            bytes = [UInt8](repeating: 0, count: Int(length))
        }
        throw Problem("Unexpected reply from the Blood engine.")
    }

    static func compile(_ library: Library, data: Data? = nil) throws -> [Compiled] {
        let plan: Plan = try invoke(1, data ?? JSONEncoder().encode(library))
        guard plan.error.isEmpty else {
            throw Problem(
                plan.error, ruleId: plan.ruleId.isEmpty ? nil : plan.ruleId, step: plan.step == 0 ? nil : plan.step,
                conflictId: plan.conflictId.isEmpty ? nil : plan.conflictId)
        }
        guard plan.bindings.map(\.id) == library.rules.map(\.id) else { throw Problem("Incomplete rule plan.") }
        for rule in library.rules {
            for action in rule.actions where action.kind == "imageClick" {
                _ = try ReferenceImage(action.value)
            }
            for (index, action) in rule.actions.enumerated() where action.kind == "url" || action.kind == "chrome" {
                guard let url = URL(string: action.value, encodingInvalidCharacters: false),
                    url.host?.isEmpty == false, url.user == nil, url.password == nil
                else {
                    throw Problem(
                        "\(rule.name) · Step \(index + 1). Enter a valid address without login details.",
                        ruleId: rule.id, step: index + 1)
                }
            }
        }
        return plan.bindings
    }

    static func parse(_ data: Data) throws -> Library {
        guard data.count <= limit else { throw Problem("The library exceeds 1 MiB.") }
        do { return try JSONDecoder().decode(Library.self, from: data) } catch let error as Problem {
            throw error
        } catch { throw Problem("Invalid library. Check required fields and types against ‘keyloom schema’.") }
    }
}

/// An enabled prefix selects one precomputed table for the next key.
final class Router {
    static let page = 4096
    static let replay = 8192
    private var pages = [Int: [UInt16]]()
    private(set) var activePage = 0
    func cancelPage() { activePage = 0 }
    private var tables = [String: [UInt16]]()
    private var global: [UInt16] = []
    private var local: [UInt16] = []
    private var held = [UInt16](repeating: 0, count: 128)
    var inputInProgress: Bool { activePage != 0 || held.contains(where: { $0 != 0 }) }
    var hasMacros: Bool { !tables.isEmpty }

    func install(_ library: Library, _ plan: [Compiled], scope: String) {
        tables.removeAll()
        pages.removeAll()
        let empty = [UInt16](repeating: 0, count: 2048)
        for (i, rule) in library.rules.enumerated() where rule.enabled && rule.kind == "macro" {
            let binding = plan[i]
            let id = UInt16(i + 1)
            if binding.prefix < 2048 {
                var page = Int(tables[rule.scope, default: empty][binding.prefix])
                if page == 0 {
                    page = Self.page + i + 1
                    tables[rule.scope, default: empty][binding.prefix] = UInt16(page)
                    pages[page] = empty
                    pages[page]?[53] = UInt16(Self.page)
                }
                for slot in [binding.slot] + binding.aliases where slot < 2048 { pages[page]?[slot] = id }
            } else {
                if binding.play < 2048 {
                    tables[rule.scope, default: empty][binding.play] = UInt16(Self.replay + i + 1)
                }
                for slot in [binding.slot] + binding.aliases { tables[rule.scope, default: empty][slot] = id }
            }
        }
        global = tables[""] ?? []
        focus(scope)
    }
    func focus(_ scope: String) {
        cancelPage()
        local = scope.isEmpty ? [] : (tables[scope] ?? [])
    }
    func adoptBindings(_ other: Router) {
        cancelPage()
        pages = other.pages
        tables = other.tables
        global = other.global
        local = other.local
    }
    func clear() {
        cancelPage()
        held = [UInt16](repeating: 0, count: 128)
    }
    func route(_ code: UInt64, _ flags: UInt64, _ phase: UInt64) -> Int {
        if phase == 0, activePage != 0, let next = pages[activePage] {
            cancelPage()
            return Int(kl_route(next, next.count, nil, 0, &held, 128, code, flags, phase))
        }
        let hit = Int(kl_route(global, global.count, local, local.count, &held, 128, code, flags, phase))
        if hit > Self.page && hit < Self.replay { activePage = hit }
        return hit
    }
}

struct PaletteItem: Identifiable, Equatable {
    let rule: Rule
    let feature: Action
    var id: String { rule.id }
    var shortcut: String { rule.trigger.isEmpty ? rule.alternates.first ?? "" : rule.trigger }
}

struct Snapshot {
    let library: Library
    let plan: [Compiled]
    let palettes: [Int: [PaletteItem]]
    let revision: String
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    init(_ data: Data, decoded: Library? = nil, revision hash: String? = nil) throws {
        library = try decoded ?? Engine.parse(data)
        // Normalize untrusted external JSON once so the compiler sees exactly the decoded document.
        plan = try Engine.compile(library, data: decoded == nil ? nil : data)
        var groups = [Int: [PaletteItem]]()
        for (rule, binding) in zip(library.rules, plan) where binding.paletteOwner > 0 {
            guard rule.actions.indices.contains(binding.featureStep - 1) else {
                throw Problem("Invalid palette action.")
            }
            groups[binding.paletteOwner - 1, default: []].append(
                .init(rule: rule, feature: rule.actions[binding.featureStep - 1]))
        }
        palettes = groups
        revision = hash ?? Self.digest(data)
    }
}

struct LiveStatus: Codable, Equatable {
    let pid: Int32
    let state: String
    let revision: String?
    let macrosActive: Bool
    let keyboardsMapped: Int
    let accessibility: Bool
    let inputMonitoring: String
    let lastError: String?
    var screenRecording: Bool?
    var mappedDeviceIDs: [String]?
    var liveTests: [String: String]?

    var agentControl: Bool?
    var appPath: String?
    var appVersion: String?
    var posting: Bool?
    static func current() -> LiveStatus? { try? AgentPort.request(["status"]).live }
}

struct Store {
    let directory: URL
    var path: URL { directory.appendingPathComponent("rules.json") }
    init(directory: URL? = nil) {
        #if DEVELOPMENT || CAPTURE || CLI_ONLY
            let folder = "Keyloom Development"
        #else
            let folder = "Keyloom"
        #endif
        self.directory =
            directory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folder, isDirectory: true)
    }
    func prepare() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    static func read(_ file: FileHandle) throws -> Data {
        var data = Data()
        while let block = try file.read(upToCount: 65536), !block.isEmpty {
            data.append(block)
            if data.count > Engine.limit { throw Problem("The library exceeds 1 MiB.") }
        }
        return data
    }
    func bytes() throws -> Data {
        guard FileManager.default.fileExists(atPath: path.path) else { return try Self.encode(Library()) }
        let file = try FileHandle(forReadingFrom: path)
        defer { try? file.close() }
        return try Self.read(file)
    }
    func load() throws -> Snapshot { try Snapshot(bytes()) }
    func changed(since revision: String?) throws -> Snapshot? {
        let data = try bytes()
        let hash = Snapshot.digest(data)
        if hash == revision { return nil }
        return try Snapshot(data, revision: hash)
    }
    func save(_ library: Library, expecting revision: String) throws -> Snapshot {
        let data = try Self.encode(library)
        let result = try Snapshot(data, decoded: library)
        try prepare()
        let fd = open(directory.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd != -1 else { throw Problem("Cannot open the library lock.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Problem("Library busy. Please try again.") }
        let current = try bytes()
        guard Snapshot.digest(current) == revision else {
            throw Problem("Rules changed elsewhere. Reload before saving.")
        }
        if data == current && FileManager.default.fileExists(atPath: path.path) { return result }
        try current.write(to: directory.appendingPathComponent("rules.previous.json"), options: .atomic)
        try data.write(to: path, options: .atomic)
        guard chmod(path.path, 0o600) == 0 else { throw Problem("Cannot set library permissions.") }
        return result
    }
}
