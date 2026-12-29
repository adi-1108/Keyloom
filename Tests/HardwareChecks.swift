import Foundation

/// A single disposable service. Tests must never call the real keyboard setter.
private final class FakeKeyboard: KeyboardService {
    var registry: String
    var keyboard: Keyboard
    var entries: [Pair] = []
    var writeCount = 0
    var refuse = false
    init(_ registry: String, _ device: String) {
        self.registry = registry
        keyboard = Keyboard(id: device, name: "Fixture")
    }
    func read() throws -> [Pair] { entries }
    func write(_ pairs: [Pair]) throws {
        if refuse { throw Problem("Write refused by fixture.") }
        entries = pairs.reversed()
        writeCount += 1
    }
}

enum HardwareChecks {
    static func exercise(_ check: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keyloom-check-" + UUID().uuidString)
        let store = Store(directory: root)
        try store.prepare()
        let service = FakeKeyboard("fixture1", "20:1")
        let second = FakeKeyboard("fixture2", "20:2")
        let foreign = Pair(src: 0x7_0000_0004, dst: 0x7_0000_0005)
        let caps = Pair(src: 0x7_0000_0039, dst: 0x7_0000_0029)
        service.entries = [foreign]
        var connected: [any KeyboardService] = [service, second]
        let hardware = Hardware(store: store, discover: { connected })
        var remap = Rule.examples[1]
        remap.enabled = true
        remap.device = service.keyboard.id
        let snapshot = try Snapshot(Store.encode(Library(rules: [remap])))
        let journal = root.appendingPathComponent("active-hardware.json")
        switch check {
        case "disconnect":
            _ = try hardware.sync(snapshot)
            precondition(service.writeCount == 1 && second.writeCount == 0)
            precondition(service.entries.contains(caps) && service.entries.contains(foreign))
            _ = try hardware.sync(snapshot)
            precondition(service.writeCount == 1)
            connected = []
            _ = try hardware.sync(nil)
            precondition(service.writeCount == 1)
        case "restore":
            _ = try hardware.sync(snapshot)
            let recovered = Hardware(store: store, discover: { connected })
            _ = try recovered.sync(nil)
            precondition(service.entries == [foreign])
        case "external":
            _ = try hardware.sync(snapshot)
            let changed = Pair(src: caps.src, dst: 0x7_0000_0028)
            service.entries = [foreign, changed]
            _ = try hardware.sync(nil)
            precondition(service.entries == [foreign, changed] && service.writeCount == 1)
        case "corrupt":
            try Data("{".utf8).write(to: journal)
            _ = try hardware.sync(nil)
            precondition(hardware.warning != nil && service.writeCount == 0)
            _ = try hardware.sync(nil)
        case "partial":
            remap.device = ""
            let all = try Snapshot(Store.encode(Library(rules: [remap])))
            second.refuse = true
            var refused = false
            do { _ = try hardware.sync(all) } catch { refused = true }
            precondition(refused)
            _ = try hardware.sync(nil)
            precondition(service.entries == [foreign] && second.writeCount == 0)
        case "failed-discovery":
            _ = try hardware.sync(snapshot)
            let saved = try Data(contentsOf: journal)
            let unavailable = Hardware(store: store, discover: { throw Problem("Cannot enumerate.") })
            var failed = false
            do { _ = try unavailable.sync(nil) } catch { failed = true }
            let after = try Data(contentsOf: journal)
            precondition(failed && saved == after && service.writeCount == 1)
        case "partial-restore":
            remap.device = ""
            _ = try hardware.sync(Snapshot(Store.encode(Library(rules: [remap]))))
            service.refuse = true
            var failed = false
            do { _ = try hardware.sync(nil) } catch { failed = true }
            precondition(failed && second.entries.isEmpty && service.entries.contains(caps))
            service.refuse = false
            _ = try hardware.sync(nil)
            precondition(service.entries == [foreign])
        default: throw Problem("Unknown fake-device check.")
        }
        print("HID fixture passed", check)
    }
}
