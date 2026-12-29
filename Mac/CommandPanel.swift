import AppKit
import ApplicationServices
import SwiftUI

struct CommandChoice: Identifiable {
    let id = UUID()
    let title: String
    var detail = ""
    var symbol = "command"
    var icon: NSImage? = nil
    var run: () throws -> Void
}

struct CommandList: View {
    let title: String
    let entries: [CommandChoice]
    let submit: (CommandChoice?) -> Void
    let queryAction: ((String) -> Void)?
    @Binding var query: String
    @Binding var index: Int
    @FocusState private var focus: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(title, text: $query).textFieldStyle(.plain).focused($focus).font(.title3)
                Button("Esc") { submit(nil) }.buttonStyle(.plain).foregroundStyle(.secondary)
            }.padding(18)
            Divider()
            if queryAction != nil {
                Text("Press Return to open your search in the browser.").foregroundStyle(.secondary).padding()
            } else if entries.isEmpty {
                Text("No matches").foregroundStyle(.secondary).padding(24)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { i, item in
                                Button {
                                    submit(item)
                                } label: {
                                    HStack(spacing: 10) {
                                        if let icon = item.icon {
                                            Image(nsImage: icon).resizable().frame(width: 23, height: 23)
                                        } else {
                                            Image(systemName: item.symbol).frame(width: 23).foregroundStyle(
                                                Color.accentInk)
                                        }
                                        Text(item.title).lineLimit(1).truncationMode(.tail)
                                        Spacer(minLength: 12)
                                        Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }.frame(height: 36).padding(.horizontal, 9)
                                        .background(
                                            i == index ? Color.iris.opacity(0.2) : .clear,
                                            in: RoundedRectangle(cornerRadius: 7)
                                        )
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).id(i)
                            }
                        }.padding(7)
                    }.frame(height: min(310, CGFloat(entries.count) * 37 + 14))
                        .onChange(of: index) { _, i in scroll.scrollTo(i) }
                }
            }
        }.frame(width: 490).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .onAppear { focus = true }
    }
}

private final class SearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor final class CommandPanel: NSObject, NSWindowDelegate {
    private var window: SearchPanel?
    private var monitor: Any?
    private var query = ""
    private var index = 0
    private var options: [CommandChoice] = []
    private var shown: [CommandChoice] = []
    private var title = ""
    private var held: NSEvent.ModifierFlags = []
    private var search: ((String) -> Void)?
    var failure: ((String) -> Void)?
    var visible: Bool { window != nil }
    func show(
        _ name: String, entries: [CommandChoice], held: NSEvent.ModifierFlags = [], submit: ((String) -> Void)? = nil
    ) {
        close()
        title = name
        options = entries
        search = submit
        self.held = NSEvent.modifierFlags.intersection(held)
        query = ""
        index = 0
        let panel = SearchPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window = panel
        panel.delegate = self
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        refresh()
        panel.makeKeyAndOrderFront(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true else { return event }
            if event.type == .flagsChanged {
                if !self.held.isEmpty && event.modifierFlags.intersection(self.held).isEmpty { self.confirm() }
                return event
            }
            switch event.keyCode {
            case 53: self.close()
            case 36, 76: self.confirm()
            case 125, 48: self.advance(event.modifierFlags.contains(.shift) ? -1 : 1)
            case 126: self.advance(-1)
            default: return event
            }
            return nil
        }
    }
    private func refresh() {
        guard let window else { return }
        shown = options.filter { query.isEmpty || ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(query) }
        let root = CommandList(
            title: title, entries: shown, submit: { [weak self] option in self?.choose(option) }, queryAction: search,
            query: Binding(
                get: { [weak self] in self?.query ?? "" },
                set: { [weak self, weak window] text in
                    self?.query = text
                    self?.index = 0
                    DispatchQueue.main.async { [weak self, weak window] in
                        guard let self, let window, self.window === window, self.query == text else { return }
                        self.refresh()
                    }
                }),
            index: Binding(get: { [weak self] in self?.index ?? 0 }, set: { [weak self] value in self?.index = value }))
        let host: NSHostingView<CommandList>
        if let existing = window.contentView as? NSHostingView<CommandList> {
            existing.rootView = root
            host = existing
        } else {
            host = NSHostingView(rootView: root)
            window.contentView = host
        }
        let size = host.fittingSize
        let screen =
            (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame
            ?? .zero
        window.setFrame(
            NSRect(
                x: screen.midX - size.width / 2, y: screen.midY + 160 - size.height, width: size.width,
                height: size.height), display: true)
    }
    func advance(_ amount: Int) {
        guard !shown.isEmpty else { return }
        index = (index + amount + shown.count) % shown.count
        refresh()
    }
    private func confirm() {
        if let search {
            let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            close()
            search(value)
        } else if shown.indices.contains(index) {
            choose(shown[index])
        }
    }
    private func choose(_ item: CommandChoice?) {
        close()
        guard let item else { return }
        do { try item.run() } catch { failure?(error.localizedDescription) }
    }
    func windowDidResignKey(_ notification: Notification) { close() }
    func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
        options = []
        shown = []
        search = nil
        query = ""
    }
}

@MainActor enum Switcher {
    static func apps(_ active: NSRunningApplication, recents: [pid_t]) -> [CommandChoice] {
        let list = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != active.processIdentifier
        }.sorted {
            (recents.firstIndex(of: $0.processIdentifier) ?? Int.max)
                < (recents.firstIndex(of: $1.processIdentifier) ?? Int.max)
        }
        return list.map { app in
            CommandChoice(title: app.localizedName ?? "Application", icon: app.icon) {
                guard app.activate(options: .activateAllWindows) else {
                    throw Problem("This app is no longer running.")
                }
            }
        }
    }

    static func windows(_ app: NSRunningApplication) throws -> [CommandChoice] {
        let client = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(client, 0.3)
        func value(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, key as CFString, &result) == .success else { return nil }
            return result
        }
        guard let windows = value(client, kAXWindowsAttribute) as? [AXUIElement], !windows.isEmpty else {
            throw Problem("No accessible windows for this app.")
        }
        let current = value(client, kAXFocusedWindowAttribute)
        return windows.sorted { a, b in
            guard let current else { return false }
            return !CFEqual(a, current) && CFEqual(b, current)
        }.enumerated().map { i, window in
            AXUIElementSetMessagingTimeout(window, 0.3)
            let name = value(window, kAXTitleAttribute) as? String ?? ""
            return CommandChoice(
                title: name.isEmpty ? "Window \(i+1)" : name, detail: app.localizedName ?? "", symbol: "macwindow"
            ) {
                _ = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                _ = app.activate()
                guard AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success else {
                    throw Problem("The window did not respond.")
                }
                _ = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
        }
    }
}
#if CAPTURE
    extension CommandPanel {
        func checkSelection() throws {
            var picked = -1
            let choices = (0..<8).map { i in CommandChoice(title: "Action \(i)") { picked = i } }
            show("Pick", entries: choices)
            advance(2)
            confirm()
            guard picked == 2, !visible else { throw Problem("Could not select a command.") }
            show("Filter", entries: choices)
            query = "Action 7"
            refresh()
            confirm()
            guard picked == 7 else { throw Problem("Search selected the wrong result.") }
            var term = ""
            show("Query", entries: []) { term = $0 }
            query = "  test  "
            confirm()
            guard term == "test" else { throw Problem("Search failed.") }
        }
    }
#endif
