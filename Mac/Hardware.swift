import AppKit
import IOKit.hidsystem

struct Pair: Codable, Hashable {
    let src, dst: UInt64
}

struct Change: Encodable { let current, owned, wanted: [Pair] }
struct Merged: Decodable {
    let error: String
    let merged, owned: [Pair]
}

struct Keyboard: Identifiable, Codable {
    let id, name: String
    var title: String { "\(name)  (\(id))" }
}

protocol KeyboardService {
    var registry: String { get }
    var keyboard: Keyboard { get }
    func read() throws -> [Pair]
    func write(_ pairs: [Pair]) throws
}

private struct Service: KeyboardService {
    let client: IOHIDEventSystemClient
    let handle: IOHIDServiceClient
    let registry: String
    let keyboard: Keyboard
    private static let mapKey = "UserKeyMapping" as CFString
    private static let from = "HIDKeyboardModifierMappingSrc"
    private static let to = "HIDKeyboardModifierMappingDst"

    static func connected() throws -> [any KeyboardService] {
        let client = IOHIDEventSystemClientCreateSimpleClient(nil)
        guard let items = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else {
            throw Problem("macOS could not list keyboards. No mappings were changed.")
        }
        return items.compactMap { item in
            guard IOHIDServiceClientConformsTo(item, 1, 6) != 0,
                let reg = IOHIDServiceClientGetRegistryID(item) as? NSNumber
            else { return nil }
            let vendor = IOHIDServiceClientCopyProperty(item, "VendorID" as CFString) as? NSNumber
            let product = IOHIDServiceClientCopyProperty(item, "ProductID" as CFString) as? NSNumber
            let name = IOHIDServiceClientCopyProperty(item, "Product" as CFString) as? String ?? "Keyboard"
            let id = vendor.flatMap { v in product.map { "\(v):\($0)" } } ?? ""
            return Service(
                client: client, handle: item, registry: reg.stringValue,
                keyboard: Keyboard(id: id, name: name))
        }
    }

    func read() throws -> [Pair] {
        guard let raw = IOHIDServiceClientCopyProperty(handle, Self.mapKey) else {
            // An unset property is normally nil. Verify the service itself is still readable.
            guard
                IOHIDServiceClientCopyProperty(handle, "PrimaryUsage" as CFString) != nil
                    || IOHIDServiceClientCopyProperty(handle, "ProductID" as CFString) != nil
            else {
                throw Problem("Lost contact with \(keyboard.name). No mappings were changed.")
            }
            return []
        }
        guard let rows = raw as? [[String: NSNumber]] else {
            throw Problem("Could not read mappings on \(keyboard.name).")
        }
        return try rows.map { row in
            guard row.count == 2, let src = row[Self.from], let dst = row[Self.to] else {
                throw Problem("An unfamiliar mapping on \(keyboard.name) was left untouched.")
            }
            return Pair(src: src.uint64Value, dst: dst.uint64Value)
        }
    }

    func write(_ pairs: [Pair]) throws {
        let rows = pairs.map { [Self.from: NSNumber(value: $0.src), Self.to: NSNumber(value: $0.dst)] }
        guard IOHIDServiceClientSetProperty(handle, Self.mapKey, rows as CFArray) else {
            throw Problem(
                "macOS did not confirm the change on \(keyboard.name). Check Input Monitoring in System Settings.")
        }
    }
}

/// The journal records only pairs we added. Service IDs are unique for a boot.
final class Hardware {
    private struct Connection {
        let pad: SidePad
        let pairs: [Pair]
        let dual: [UInt32: PadGestures.Binding]
    }
    private var pads = [String: Connection]()
    var inputInProgress: Bool { pads.values.contains { $0.pad.inputInProgress } }
    private let journal: URL
    private let store: Store
    private var owned: [String: [Pair]] = [:]
    private var loaded = false
    private let discover: () throws -> [any KeyboardService]
    private(set) var warning: String?
    private(set) var installed = 0
    private(set) var mappedIDs = Set<String>()
    func focus(_ scope: String) { for connection in pads.values { connection.pad.focus(scope) } }
    private(set) var offline: [String] = []

    static func same(_ a: [Pair], _ b: [Pair]) -> Bool {
        a.count == b.count && Set(a) == Set(b)
    }
    private var boot: String {
        var bytes = [CChar](repeating: 0, count: 64)
        var count = bytes.count
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &count, nil, 0) == 0 else { return "" }
        return String(cString: bytes)
    }
    private struct Journal: Codable {
        let boot: String
        let pairs: [String: [Pair]]
    }

    init(store: Store, discover: @escaping () throws -> [any KeyboardService] = Service.connected) {
        self.discover = discover
        self.store = store
        journal = store.directory.appendingPathComponent("active-hardware.json")
    }

    static func devices() -> [Keyboard] {
        var seen = Set<String>()
        return ((try? Service.connected()) ?? []).map(\.keyboard).filter {
            !$0.id.isEmpty && seen.insert($0.id).inserted
        }
        .sorted { $0.name < $1.name }
    }

    private func persist(_ pairs: [String: [Pair]]) throws {
        guard pairs != owned else { return }
        try store.prepare()
        let session = boot
        guard !session.isEmpty else { throw Problem("Cannot confirm this Mac’s current keyboard session.") }
        try Store.encode(Journal(boot: session, pairs: pairs)).write(to: journal, options: .atomic)
        owned = pairs
    }

    private func recover() throws {
        if loaded { return }
        if FileManager.default.fileExists(atPath: journal.path) {
            let data = try Data(contentsOf: journal)
            do {
                let saved = try JSONDecoder().decode(Journal.self, from: data)
                let session = boot
                guard !session.isEmpty else { throw Problem("Could not confirm the keyboard session.") }
                if saved.boot == session { owned = saved.pairs }
            } catch is DecodingError {
                // Never guess which mappings belong to us or clear a foreign entry.
                let backup = store.directory.appendingPathComponent("hardware-recovery-\(UUID().uuidString).json")
                try FileManager.default.moveItem(at: journal, to: backup)
                warning =
                    "Saved keyboard state was damaged. Previous mappings were left intact. Reconnect that keyboard or restart your Mac to reset them."
            }
        }
        loaded = true
    }

    struct Probe {
        let id: String
        let input: (UInt32, Bool) -> Void
    }
    @discardableResult
    func sync(_ snapshot: Snapshot?, probe: Probe? = nil) throws -> [String] {
        var previous = pads
        pads.removeAll(keepingCapacity: true)
        defer { for connection in previous.values { connection.pad.disconnect() } }
        if snapshot == nil {
            for connection in previous.values { connection.pad.disconnect() }
            previous.removeAll()
        }
        installed = 0
        mappedIDs.removeAll()
        offline = []
        try recover()
        var mappings: [(String, Pair)] = []
        var dual = [String: [UInt32: PadGestures.Binding]]()
        if let snapshot {
            for (rule, binding) in zip(snapshot.library.rules, snapshot.plan) where rule.enabled && rule.remap {
                if let probe, rule.device != probe.id { continue }
                mappings.append((rule.device, Pair(src: binding.source, dst: binding.destination)))
                if binding.holdMS > 0 {
                    dual[rule.device, default: [:]][UInt32(binding.source & 0xffff)] = try .init(
                        tap: SidePad.output(binding.destination), hold: SidePad.output(binding.heldDestination),
                        threshold: binding.holdMS, scope: rule.scope)
                }
            }
        }
        if owned.isEmpty && mappings.isEmpty { return [] }
        let services = try discover()
        let online = Set(services.map { $0.keyboard.id })
        offline = Set(mappings.map { $0.0 }.filter { !$0.isEmpty && !online.contains($0) }).sorted()
        if services.isEmpty && mappings.contains(where: { $0.0.isEmpty }) {
            throw Problem("Waiting for a keyboard to connect.")
        }
        // Keep missing registry IDs until this boot ends. Transient discovery gaps must
        // never make a later pause forget ownership of a still-attached keyboard.
        var failures: [String] = []
        // Button destinations must never be passed to UserKeyMapping.
        let padIDs = Set(mappings.filter { $0.1.dst >> 32 == 9 }.map { $0.0 }).union(dual.keys).union(
            probe.map { [$0.id] } ?? [])
        var handled = Set<String>()
        for service in services {
            let wanted = mappings.filter { $0.0.isEmpty || $0.0 == service.keyboard.id }.map { $0.1 }
            let prior = owned[service.registry] ?? []
            if wanted.isEmpty && prior.isEmpty { continue }
            do {
                if padIDs.contains(service.keyboard.id) {
                    guard handled.insert(service.keyboard.id).inserted else { continue }
                    guard services.filter({ $0.keyboard.id == service.keyboard.id }).count == 1 else {
                        throw Problem("Connect only one keypad of this model.")
                    }
                    guard
                        NSRunningApplication.runningApplications(
                            withBundleIdentifier: "org.pqrs.Karabiner-Core-Service"
                        ).isEmpty
                    else {
                        throw Problem(
                            "Karabiner is handling the mouse. Quit Karabiner before using Keyloom’s mouse remaps.")
                    }
                    guard try service.read().allSatisfy(prior.contains) else {
                        throw Problem("A different tool maps this keypad. Its mappings were left in place.")
                    }
                    let bindings = dual[service.keyboard.id] ?? [:]
                    let old = previous.removeValue(forKey: service.registry)
                    let plan = SidePad.plan(wanted, routeAll: probe != nil || !bindings.isEmpty)
                    if let old, probe == nil, old.pad.check == nil, Self.same(old.pairs, wanted), old.dual == bindings,
                        AXIsProcessTrusted(),
                        CGPreflightPostEventAccess(),
                        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
                    {
                        try reconcile(service, prior: prior, wanted: plan.system)
                        pads[service.registry] = old
                    } else {
                        old?.pad.disconnect()
                        let pad = SidePad()
                        pad.check = probe?.input
                        try pad.connect(service.keyboard.id, pairs: plan.routed, dual: bindings)
                        try reconcile(service, prior: prior, wanted: plan.system)
                        pads[service.registry] = Connection(pad: pad, pairs: wanted, dual: bindings)
                    }
                } else {
                    try reconcile(service, prior: prior, wanted: wanted)
                }
                if !wanted.isEmpty {
                    installed += 1
                    mappedIDs.insert(service.keyboard.id)
                }
            } catch {
                failures.append(error.localizedDescription)
                if padIDs.contains(service.keyboard.id) {
                    previous.removeValue(forKey: service.registry)?.pad.disconnect()
                    if let held = owned[service.registry] {
                        do { try reconcile(service, prior: held, wanted: []) } catch {
                            failures.insert("Could not restore keypad. Pause and reconnect it.", at: 0)
                        }
                    }
                }
            }
        }
        if let first = failures.first {
            throw Problem(first + (failures.count > 1 ? " Plus \(failures.count - 1) other keyboard errors." : ""))
        }
        return offline
    }

    private func reconcile(_ service: any KeyboardService, prior: [Pair], wanted: [Pair]) throws {
        let before = try service.read()
        let request = Change(current: before, owned: prior, wanted: wanted)
        let update: Merged = try Engine.invoke(2, JSONEncoder().encode(request))
        guard update.error.isEmpty else { throw Problem("\(service.keyboard.name). \(update.error)") }
        var after = owned
        after[service.registry] = update.owned.isEmpty ? nil : update.owned
        if !Self.same(before, update.merged) {
            var pending = owned
            pending[service.registry] = prior + update.owned.filter { !prior.contains($0) }
            try persist(pending)
            guard try Self.same(service.read(), before) else {
                var original = owned
                original[service.registry] = prior.isEmpty ? nil : prior
                try persist(original)
                throw Problem("Keyboard mappings changed during the update. Try again.")
            }
            try service.write(update.merged)
            guard try Self.same(service.read(), update.merged) else {
                throw Problem("Could not verify the mappings on \(service.keyboard.name).")
            }
        }
        try persist(after)
    }
}
