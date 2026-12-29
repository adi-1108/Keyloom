import AppKit
import SwiftUI

extension Action {
    var pointerAction: Bool { ["imageClick", "clickAt", "dragFrom"].contains(kind) }
    var interactive: Bool {
        ["quick", "history", "savedClips", "webSearch", "findMacro", "switchApp", "switchWindow"].contains(kind)
    }
}

/// Separate transparent panels let a path cross screens with different scale factors.
@MainActor final class TargetOverlay {
    private var panels = [NSPanel]()
    private var timeout: DispatchWorkItem?
    func clear() {
        timeout?.cancel()
        timeout = nil
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
    }
    func draw(_ mark: Pointer.Mark) {
        clear()
        guard let first = NSScreen.screens.first else { return }
        for screen in NSScreen.screens {
            let panel = NSPanel(
                contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                defer: false)
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = TargetDrawing(mark: mark, display: screen.frame, height: first.frame.height)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        let end = DispatchWorkItem { [weak self] in self?.clear() }
        timeout = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: end)
    }
}

final class TargetDrawing: NSView {
    let mark: Pointer.Mark, display: CGRect, height: CGFloat
    init(mark: Pointer.Mark, display: CGRect, height: CGFloat) {
        self.mark = mark
        self.display = display
        self.height = height
        super.init(frame: CGRect(origin: .zero, size: display.size))
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        func local(_ p: CGPoint) -> CGPoint {
            let a = Pointer.appKitPoint(p, height: height)
            return CGPoint(x: a.x - display.minX, y: a.y - display.minY)
        }
        func stroke(_ path: NSBezierPath, _ color: NSColor) {
            NSColor.black.withAlphaComponent(0.65).setStroke()
            path.lineWidth = 6
            path.stroke()
            color.setStroke()
            path.lineWidth = 3
            path.stroke()
        }
        func ring(_ point: CGPoint, _ color: NSColor) {
            stroke(NSBezierPath(ovalIn: CGRect(x: point.x - 11, y: point.y - 11, width: 22, height: 22)), color)
        }
        if let rect = mark.box {
            let origin = local(CGPoint(x: rect.minX, y: rect.maxY))
            stroke(
                NSBezierPath(roundedRect: CGRect(origin: origin, size: rect.size), xRadius: 4, yRadius: 4), .systemTeal)
        }
        let p = local(mark.point)
        if let end = mark.end {
            let line = NSBezierPath()
            line.move(to: p)
            line.line(to: local(end))
            stroke(line, .systemTeal)
            ring(local(end), .systemGreen)
        }
        ring(p, .systemOrange)
    }
}

/// Step runs one instruction per explicit click. Preview has no route into Runner.start.
@MainActor final class DebugSession: ObservableObject {
    let rule: Rule, plan: Compiled
    let canStep: Bool
    @Published var index = 0
    @Published var note = ""
    @Published var busy = false
    @Published var finished = false
    @Published var targetIndex = 0
    let overlay = TargetOverlay()
    private var panel: NSPanel?
    private var task: Task<Void, Never>?
    private let runner = Runner()
    private var next: CheckedContinuation<Void, Error>?
    private var expected: NSRunningApplication?
    private var original: CGPoint?
    private var onClose: (() -> Void)?
    private var failed = false
    init(rule: Rule, plan: Compiled, canStep: Bool) {
        self.rule = rule
        self.plan = plan
        self.canStep = canStep
        targetIndex = rule.actions.firstIndex(where: \.pointerAction) ?? 0
        note = "Switch to the target app. Test target only draws an outline."
    }
    func show(test: Int?, previous: NSRunningApplication?, close: @escaping () -> Void) {
        onClose = close
        runner.previous = previous
        runner.failure = { [weak self] error in
            self?.note = error
            self?.failed = true
        }
        runner.changed = { [weak self] running in
            guard let self, !running else { return }
            self.busy = false
            self.finished = true
            if !self.failed { self.note = "Done. All steps completed." }
        }
        let area = NSScreen.main?.visibleFrame ?? .zero
        let size = CGSize(width: 390, height: 238)
        let window = NSPanel(
            contentRect: CGRect(origin: CGPoint(x: area.maxX - size.width - 22, y: area.minY + 26), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isFloatingPanel = true
        window.isMovableByWindowBackground = true
        window.hidesOnDeactivate = false
        window.level = .floating
        window.backgroundColor = .clear
        window.isOpaque = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = NSHostingView(rootView: DebuggerView(session: self))
        window.orderFrontRegardless()
        panel = window
        if let test {
            targetIndex = test
            preview()
        }
    }
    private func target() throws -> NSRunningApplication {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else {
            throw Problem("Bring the target app to the front first.")
        }
        if let expected {
            guard expected.processIdentifier == app.processIdentifier else {
                throw Problem("Return to the original app to continue.")
            }
        } else if !rule.scope.isEmpty && app.bundleIdentifier != rule.scope {
            throw Problem("Bring " + appTitle(rule.scope) + " to the front first.")
        }
        try Runner.requireFocus(app)
        return app
    }
    private func countdown() async throws {
        for i in (1...3).reversed() {
            note =
                "Switch to " + (rule.scope.isEmpty ? "the target app" : appTitle(rule.scope))
                + " and position the pointer · \(i)"
            try await Task.sleep(for: .seconds(1))
        }
        try Task.checkCancellation()
    }
    func preview() {
        guard !busy, rule.actions.indices.contains(targetIndex), rule.actions[targetIndex].pointerAction else { return }
        overlay.clear()
        busy = true
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.busy = false }
            do {
                try await self.countdown()
                let app = try self.target()
                guard let dest = self.original ?? CGEvent(source: nil)?.location else {
                    throw Problem("Cursor unavailable.")
                }
                let mark = try await Pointer.preview(
                    self.rule.actions[self.targetIndex], destination: dest, target: app)
                try Task.checkCancellation()
                self.overlay.draw(mark)
                self.note =
                    mark.end == nil
                    ? "Orange marks the click. No input sent." : "Orange to green shows the drag. No input sent."
            } catch is CancellationError {} catch { self.note = error.localizedDescription }
        }
    }
    func step() {
        guard canStep, !busy, !finished else { return }
        overlay.clear()
        busy = true
        if let continuation = next {
            do { _ = try target() } catch {
                busy = false
                note = error.localizedDescription
                return
            }
            next = nil
            note = "Running one step…"
            continuation.resume()
            return
        }
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // Require a focused target before starting the countdown for a real action.
                self.expected = try self.target()
                if self.rule.actions.contains(where: { $0.kind == "dragFrom" }) { try await self.countdown() }
                let app = try self.target()
                self.original = CGEvent(source: nil)?.location
                self.note = "Running one step…"
                self.runner.start(self.plan, scope: self.rule.scope, initial: app) { [weak self] index, app in
                    guard let self, self.panel != nil else { throw CancellationError() }
                    guard index > 0 else { return }
                    self.expected = app
                    self.index = index
                    if self.rule.actions[index].pointerAction { self.targetIndex = index }
                    self.note = "Paused before step \(index+1). Step runs this action."
                    self.busy = false
                    try await withCheckedThrowingContinuation { self.next = $0 }
                }
            } catch is CancellationError {} catch {
                self.busy = false
                self.note = error.localizedDescription
            }
        }
    }
    func close() {
        task?.cancel()
        runner.cancel()
        next?.resume(throwing: CancellationError())
        next = nil
        overlay.clear()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        onClose?()
        onClose = nil
    }
}

struct DebuggerView: View {
    @ObservedObject var session: DebugSession
    var body: some View {
        let rule = session.rule
        let action = rule.actions[session.index]
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(rule.name).font(.headline).lineLimit(1)
                Spacer()
                Button("Close") { session.close() }
            }
            Text("Step \(session.index+1) of \(rule.actions.count)  ·  " + action.title).fontWeight(.medium)
            Text(action.summary).lineLimit(1).foregroundStyle(.secondary)
            if rule.actions.contains(where: \.pointerAction) {
                HStack {
                    Picker("Preview", selection: $session.targetIndex) {
                        ForEach(rule.actions.indices.filter { rule.actions[$0].pointerAction }, id: \.self) { i in
                            Text("\(i+1). " + rule.actions[i].title).tag(i)
                        }
                    }.labelsHidden()
                    Button("Test target") { session.preview() }
                }.disabled(session.busy)
            }
            Spacer(minLength: 0)
            Text(session.note).font(.callout).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(session.canStep ? "Step sends real input." : "Start and enable the rule to step.").font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Step", systemImage: "forward.end.fill") { session.step() }.disabled(
                    !session.canStep || session.busy || session.finished)
            }
        }.padding(16).frame(width: 390, height: 238).background(
            .regularMaterial, in: RoundedRectangle(cornerRadius: 14)
        )
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.line))
    }
}
