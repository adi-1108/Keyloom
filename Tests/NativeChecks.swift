import AppKit
import Foundation

/// Exercise macOS event handling without creating a tap, posting input or writing to a device.
private func eventChecks() throws {
    var rule = Rule.examples[0]
    rule.enabled = true
    rule.trigger = "cmd+shift+k"
    let library = Library(rules: [rule])
    let tap = KeyTap()
    var seen: [Int] = []
    tap.onTrigger = { seen.append($0) }
    tap.router.install(library, try Engine.compile(library), scope: "")
    guard let posted = CGEvent(keyboardEventSource: nil, virtualKey: 40, keyDown: true),
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 40, keyDown: true),
        let repeated = CGEvent(keyboardEventSource: nil, virtualKey: 40, keyDown: true),
        let release = CGEvent(keyboardEventSource: nil, virtualKey: 40, keyDown: false)
    else {
        throw Problem("Could not create the local test event.")
    }
    event.flags = [.maskCommand, .maskShift]
    posted.flags = event.flags
    posted.setIntegerValueField(.eventSourceUserData, value: eventStamp)
    precondition(!tap.filter(.keyDown, posted))
    tap.skipFront = true
    precondition(!tap.filter(.keyDown, event))
    tap.skipFront = false
    precondition(tap.filter(.keyDown, event))
    repeated.flags = event.flags
    repeated.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    precondition(tap.filter(.keyDown, repeated))
    tap.skipFront = true
    release.flags = []
    precondition(tap.filter(.keyUp, release))
    precondition(!tap.filter(.keyUp, release))
    precondition(seen == [0])
    print("Local keyboard event sequence passed")
}

private func hardwareChecks() throws {
    let first = Pair(src: 0x7_0000_0039, dst: 0x7_0000_0029)
    let second = Pair(src: 0x7_0000_00e6, dst: 0x7_0000_0028)
    let request = Change(current: [first], owned: [first], wanted: [second])
    let response: Merged = try Engine.invoke(2, JSONEncoder().encode(request))
    precondition(response.error.isEmpty && response.merged == [second] && response.owned == [second])
    print("HID plan round trip passed")
}

private func packetsCheck() throws {
    let content = String(repeating: "a", count: 19) + "👋🏽"
    let pieces = Runner.packets(content + "\r\n\tHi\r")
    precondition(pieces.map(\.code) == [0, 0, 36, 48, 0, 36])
    precondition(pieces.allSatisfy { $0.text.count <= 20 })
    precondition(pieces.prefix(2).map { String(decoding: $0.text, as: UTF16.self) }.joined() == content)
    print("Unicode packet boundaries, Return and Tab passed")
}

private func threadedCheck() throws {
    let rule = Rule(id: "one", name: "Trigger", enabled: true, trigger: "f16", actions: [.make("app")])
    let snapshot = try Snapshot(Store.encode(Library(rules: [rule])))
    let tap = KeyTap()
    tap.install(snapshot, scope: "")
    let done = DispatchSemaphore(value: 0)
    let worker = Thread {
        _ = blood_thread_enter()
        defer {
            blood_thread_leave()
            done.signal()
        }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 106, keyDown: true),
            let up = CGEvent(keyboardEventSource: nil, virtualKey: 106, keyDown: false)
        else { fatalError("No test event") }
        down.flags = []
        up.flags = []
        precondition(tap.filter(.keyDown, down))
        tap.focus(scope: "com.apple.Notes", skip: false)
        tap.install(snapshot, scope: "com.apple.Notes")
        precondition(tap.filter(.keyUp, up))
        precondition(blood_last_trap_code() == 0)
    }
    worker.start()
    precondition(done.wait(timeout: .now() + 3) == .success)
    print("Background routing across binding changes passed")
}

private func unicodeChecks() throws {
    let action = Action(kind: "text", value: "नमस्ते 👋🏽 ☕︎")
    let rule = Rule(id: "unicode", name: "Greeting", enabled: true, trigger: "f13", actions: [action])
    let compiled = try Engine.compile(Library(rules: [rule]))
    precondition(compiled.first?.steps.first?.value == action.value)
    print("Unicode round trip passed")
}

private func tryMatch(_ full: GrayImage, _ template: GrayImage) -> [CGPoint] {
    full.find(template, tolerance: 15)
}
private func importedCheck() throws {
    precondition(ImportedActions.transform("Uppercase", "résumé") == "RÉSUMÉ")
    precondition(ImportedActions.transform("LowercaseFirst", "MY Title") == "mY Title")
    precondition(ImportedActions.transform("UppercaseFirst", "") == "")
    let pattern = try GrayImage(width: 3, height: 2, pixels: [0, 255, 30, 0, 220, 255])
    var full = try GrayImage(width: 14, height: 9, pixels: Array(repeating: 70, count: 126))
    precondition(tryMatch(full, pattern).isEmpty)
    for y in 0..<2 { for x in 0..<3 { full.pixels[(y + 3) * 14 + x + 5] = pattern.pixels[y * 3 + x] } }
    precondition(tryMatch(full, pattern) == [CGPoint(x: 5, y: 3)])
    for y in 0..<2 { for x in 0..<3 { full.pixels[(y + 1) * 14 + x + 1] = pattern.pixels[y * 3 + x] } }
    precondition(tryMatch(full, pattern).count == 2)
    precondition((try? ReferenceImage("0,0,15,not_an_image")) == nil)
    print("Clipboard transformations, image match, miss and ambiguity passed")
}

private func clipCheck() throws {
    precondition(!Clip.permits(["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
    precondition(!Clip.permits(["org.nspasteboard.TransientType"]))
    precondition(!Clip.permits(["com.apple.is-remote-clipboard"]))
    precondition(!Clip.permits(["com.agilebits.onepassword"]))
    precondition(!Clip.permits(["com.apple.pasteboard.promised-file-url"]))
    precondition(Clip.permits(["public.png"]))
    let item = Clip(name: "Sample", payload: ["public.utf8-plain-text": Data("abc".utf8)])
    var recent = [Clip]()
    for _ in 0..<10 { Clip.add(item, to: &recent) }
    precondition(recent.count == 1)
    for i in 0..<40 {
        Clip.add(Clip(name: "Item", payload: ["public.utf8-plain-text": Data(String(i).utf8)]), to: &recent)
    }
    precondition(recent.count == 30)
    print("Bounded clipboard, deduplication and sensitive types passed")
}
private func scopeCheck() throws {
    let rule = Rule(
        id: "scope", name: "App", enabled: true, trigger: "f13", scope: "old.editor",
        actions: [Action(kind: "key", value: "cmd+f")])
    let launcher = Rule(
        id: "launcher", name: "Open", trigger: "f14", actions: [Action(kind: "app", value: "old.editor")])
    let library = Library(rules: [rule, launcher])
    let updated = library.retargeting("old.editor", to: "new.editor")
    precondition(updated.rules[0].scope == "new.editor" && updated.rules[1].actions[0].value == "new.editor")
    precondition(!updated.rules[1].enabled && updated.rules[0].trigger == rule.trigger)
    var conflict = rule
    conflict.id = "conflict"
    conflict.scope = "new.editor"
    let merged = Library(rules: [rule, conflict]).retargeting("old.editor", to: "new.editor")
    precondition((try? Engine.compile(merged)) == nil)
    print("App relinking preserves states and rejects conflicting triggers")
}

private func quickCheck() throws {
    let recording = QuickBuffer(slot: 634)
    precondition(QuickBuffer(slot: 12, aliases: [24]).stops == Set([12, 24]))
    precondition(recording.append(code: 0, flags: 1))
    precondition(recording.keys.count == 1 && recording.keys[0].flags == 1)
    precondition(!recording.append(code: 999, flags: 0))
    let rule = Rule(
        name: "Record", enabled: true, trigger: "ctrl+f1", actions: [Action(kind: "quick", value: "opt+f1")])
    let doc = Library(rules: [rule])
    let router = Router()
    router.install(doc, try Engine.compile(doc), scope: "")
    precondition(router.route(122, 4, 0) == 1)
    precondition(router.route(122, 4, 2) == -1)
    precondition(router.route(122, 2, 0) == Router.replay + 1 && router.activePage == 0)
    print("Quick recording and independent playback shortcut passed")
}
private func mouseCheck() throws {
    let function = try SidePad.output(0x7_0000_0068)
    let mouse = try SidePad.output(0x9_0000_000B)
    precondition(function == .key(105))
    precondition(mouse == .button(10))
    precondition((try? SidePad.output(0x9_0000_0001)) == nil)
    precondition((try? SidePad.output(0x8_0000_0005)) == nil)
    precondition(outputFlags(106, []).contains(.maskSecondaryFn))
    precondition(outputFlags(83, []).contains(.maskNumericPad))
    precondition(outputFlags(56, [], down: true).contains(.maskShift))
    precondition(!outputFlags(56, [.maskShift], down: false).contains(.maskShift))
    let pairs = [Pair(src: 0x7_0000_001E, dst: 0x7_0000_0068), Pair(src: 0x7_0000_001F, dst: 0x9_0000_000B)]
    let direct = SidePad.plan(pairs, routeAll: false)
    precondition(direct.system[0] == pairs[0] && direct.system[1].dst == 0x7_0000_0000)
    precondition(direct.routed == [pairs[1]])
    let held = SidePad.plan(pairs, routeAll: true)
    precondition(held.routed == pairs && held.system.allSatisfy { $0.dst == 0x7_0000_0000 })
    print("Side-pad keyboard and mouse report translation passed")
}

private func paletteCheck() throws {
    let rule = Rule(id: "one", name: "Test", enabled: true, trigger: "a", actions: [.make("app")], leader: "f13")
    var local = rule
    local.id = "two"
    local.scope = "org.example.App"
    let library = Library(rules: [rule, local])
    let router = Router()
    router.install(library, try Engine.compile(library), scope: "")
    precondition(router.route(0, 0, 0) == 0)
    precondition(!router.inputInProgress)
    precondition(router.route(105, 0, 0) == Router.page + 1)
    precondition(router.route(105, 0, 2) == -1)
    precondition(router.inputInProgress)
    precondition(router.route(0, 0, 0) == 1)
    precondition(router.inputInProgress && router.activePage == 0)
    precondition(router.route(0, 0, 2) == -1)
    precondition(!router.inputInProgress)
    precondition(router.route(0, 0, 0) == 0)
    router.focus(local.scope)
    precondition(router.route(105, 0, 0) == Router.page + 2)
    precondition(router.route(0, 0, 0) == 2)
    _ = router.route(105, 0, 0)
    precondition(router.route(53, 0, 0) == Router.page)
    precondition(router.route(53, 0, 2) == -1)
    _ = router.route(105, 0, 0)
    router.focus("")
    precondition(router.route(0, 0, 0) == 0)
    print("One-shot palettes, cancel and scope changes passed")
}

private func gesturesCheck() throws {
    var sequence = [String]()
    let pad = PadGestures { out, down, flags in
        sequence.append("\(out) \(down) \(flags.rawValue)")
    }
    pad.bindings[30] = .init(tap: .key(106), hold: .key(56), threshold: 250, scope: "test.editor")
    pad.bindings[31] = .init(tap: .button(4))
    pad.focus("test.editor")
    precondition(!pad.inputInProgress)
    pad.input(30, true)
    precondition(pad.inputInProgress)
    pad.input(30, true)
    precondition(sequence.isEmpty)
    pad.input(30, false)
    pad.promote(30)
    precondition(sequence == ["key(106) true 0", "key(106) false 0"])
    sequence.removeAll()
    pad.input(30, true)
    pad.input(31, true)
    pad.input(31, true)
    pad.input(31, false)
    precondition(pad.inputInProgress)
    pad.input(30, false)
    precondition(!pad.inputInProgress)
    let shift = CGEventFlags.maskShift.rawValue
    precondition(sequence == ["button(4) true \(shift)", "button(4) false \(shift)"])
    sequence.removeAll()
    pad.input(30, true)
    pad.focus("other.editor")
    pad.input(30, false)
    precondition(sequence.isEmpty)
    pad.input(30, true)
    pad.input(30, false)
    precondition(sequence == ["key(18) true 0", "key(18) false 0"])
    pad.focus("test.editor")
    pad.bindings[30]?.hold = .button(7)
    sequence.removeAll()
    pad.input(30, true)
    pad.promote(30)
    pad.promote(30)
    precondition(pad.inputInProgress)
    pad.reset()
    precondition(!pad.inputInProgress)
    pad.input(30, false)
    precondition(sequence == ["button(7) true 0", "button(7) false 0"])
    sequence.removeAll()
    pad.input(30, true)
    pad.reset()
    pad.promote(30)
    precondition(sequence.isEmpty)
    print("Tap, hold, layers, repeat, focus, cancellation and disconnect passed")
}

private func mappingPreviewCheck() throws {
    let rect = CGRect(x: -1600, y: 100, width: 1600, height: 900)
    let region = Pointer.region(
        point: CGPoint(x: 60, y: 42), dimensions: CGSize(width: 100, height: 48),
        scale: 2, divisor: 1, bounds: rect)
    precondition(region == CGRect(x: -1570, y: 121, width: 50, height: 24))
    let normal = Pointer.region(
        point: CGPoint(x: 30, y: 21), dimensions: CGSize(width: 50, height: 24),
        scale: 2, divisor: 2, bounds: rect)
    precondition(region == normal)
    precondition(Pointer.appKitPoint(CGPoint(x: -1570, y: 121), height: 900) == CGPoint(x: -1570, y: 779))
    print("Preview coordinates passed for secondary and scaled displays")
}

@main
enum NativeChecks {
    static func main() throws {
        _ = blood_thread_enter()
        defer { blood_thread_leave() }
        var checks = [
            "imported": importedCheck, "clips": clipCheck, "relink": scopeCheck, "quick": quickCheck,
            "sidepad": mouseCheck, "gestures": gesturesCheck, "preview": mappingPreviewCheck,
            "palettes": paletteCheck, "events": eventChecks,
            "hardware": hardwareChecks, "unicode": unicodeChecks,
            "packets": packetsCheck, "thread": threadedCheck,
        ]
        for name in ["disconnect", "restore", "external", "corrupt", "partial", "failed-discovery", "partial-restore"] {
            checks[name] = { try HardwareChecks.exercise(name) }
        }
        let requested = Array(CommandLine.arguments.dropFirst())
        for key in requested.isEmpty ? checks.keys.sorted() : requested {
            guard let check = checks[key] else { throw Problem("Unknown check: \(key)") }
            try check()
        }
    }
}
