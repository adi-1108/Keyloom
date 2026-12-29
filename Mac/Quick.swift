import AppKit
import Carbon.HIToolbox

struct RecordedKey {
    let code: CGKeyCode, flags: Int
    let delay: UInt64
}

/// Owned by KeyTap while the visible record panel is present. Session memory only.
final class QuickBuffer {
    let stops: Set<Int>
    private(set) var keys: [RecordedKey] = []
    private var last: UInt64?
    init(slot: Int, aliases: [Int] = []) { stops = Set([slot] + aliases) }
    func append(code: UInt64, flags: UInt64) -> Bool {
        guard code < 128, flags < 16, keys.count < 256 else { return false }
        let now = DispatchTime.now().uptimeNanoseconds
        let delay = last.map { min(500_000_000, now - $0) } ?? 0
        keys.append(RecordedKey(code: CGKeyCode(code), flags: Int(flags), delay: delay))
        last = now
        return true
    }
}

@MainActor final class QuickRecorder: NSObject {
    private var panel: NSPanel?
    private var timeout: DispatchWorkItem?
    private var playback: Task<Void, Never>?
    private var activeID: String?
    private var recordings: [String: [RecordedKey]] = [:]
    private weak var tap: KeyTap?
    var failed: ((String) -> Void)?
    var changed: ((Bool) -> Void)?
    var hasSessionData: Bool { recording || playback != nil || !recordings.isEmpty }
    var recording: Bool { activeID != nil }

    func toggle(_ rule: Rule, binding: Compiled, tap: KeyTap) {
        if recording {
            finish()
            return
        }
        guard !IsSecureEventInputEnabled(), playback == nil, tap.running else {
            failed?("Recording needs active shortcuts and a regular text field.")
            return
        }
        self.tap = tap
        let frame = NSScreen.main?.visibleFrame ?? .zero
        let panel = NSPanel(
            contentRect: NSRect(x: frame.midX - 200, y: frame.maxY - 70, width: 400, height: 54),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        let label = NSTextField(labelWithString: "●  Recording keys   ·   Esc cancels")
        label.font = .boldSystemFont(ofSize: 14)
        label.textColor = .systemRed
        label.frame = NSRect(x: 16, y: 18, width: 276, height: 20)
        panel.contentView?.addSubview(label)
        let button = NSButton(title: "Stop", target: self, action: #selector(finish))
        button.frame = NSRect(x: 296, y: 10, width: 90, height: 32)
        panel.contentView?.addSubview(button)
        panel.orderFrontRegardless()
        guard panel.isVisible else {
            failed?("Recording indicator unavailable.")
            return
        }
        self.panel = panel
        activeID = rule.id
        tap.beginCapture(slot: binding.slot, aliases: binding.aliases)
        let end = DispatchWorkItem { [weak self] in self?.cancel() }
        timeout = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: end)
        changed?(true)
    }

    @objc private func finish() {
        if let id = activeID, let saved = tap?.endCapture(), !saved.isEmpty { recordings[id] = saved }
        cancel()
    }
    func cancel(clear: Bool = false) {
        _ = tap?.endCapture()
        activeID = nil
        timeout?.cancel()
        timeout = nil
        panel?.orderOut(nil)
        panel = nil
        playback?.cancel()
        if clear { recordings.removeAll() }
        changed?(false)
    }

    func play(_ rule: Rule, binding: Compiled, target: NSRunningApplication) {
        guard playback == nil, !recording else { return }
        guard let saved = recordings[rule.id], !saved.isEmpty else {
            failed?("Record a quick macro first.")
            return
        }
        let code = CGKeyCode(binding.play % 128)
        changed?(true)
        playback = Task { @MainActor [weak self] in
            defer {
                self?.playback = nil
                self?.changed?(false)
            }
            do {
                repeat {
                    for key in saved {
                        try await Task.sleep(nanoseconds: max(key.delay, 8_000_000))
                        try Task.checkCancellation()
                        try Runner.requireFocus(target)
                        try Runner.post(code: key.code, flags: eventFlags(key.flags), text: [])
                    }
                    try await Task.sleep(for: .milliseconds(160))
                } while CGEventSource.keyState(.hidSystemState, key: code)
            } catch is CancellationError { return } catch { self?.failed?(error.localizedDescription) }
        }
    }
}
