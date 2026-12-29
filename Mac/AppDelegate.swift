import AppKit
import Carbon
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    private var model: AppModel!
    private var window: NSWindow?
    private var statusItem: NSStatusItem!
    private var runningItem: NSMenuItem!
    private var cancelItem: NSMenuItem!
    private var noticeItem: NSMenuItem!
    private var commands = NSMenuItem(title: "Run macro", action: nil, keyEquivalent: "")
    var menuOnly = false
    var predecessor: (pid: pid_t, ticket: UUID)?
    private var handoffPort: AgentPort?
    private var handoffApproved = false
    private var handoff: DispatchSourceProcess?
    private var editorLoaded = false
    private var statusSymbol = ""
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Let Launch Services finish launching the replacement before the old
        // session restores its hardware. Only one process may own the listener.
        if let (pid, ticket) = predecessor {
            guard NSRunningApplication(processIdentifier: pid)?.bundleURL?.path == Bundle.main.bundlePath else {
                NSApp.terminate(nil)
                return
            }
            // A normal Quit or a cancelled close must not revive the app.
            let gate = AgentPort()
            do {
                try gate.listen(ticket: ticket) { [weak self] request in
                    guard let self, request == ["begin"], !self.handoffApproved else { return .init(accepted: false) }
                    self.handoffApproved = true
                    return .init(accepted: true)
                }
            } catch {
                NSApp.terminate(nil)
                return
            }
            handoffPort = gate
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            handoff = source
            source.setEventHandler { [weak self] in self?.finishHandoff() }
            source.resume()
            if kill(pid, 0) != 0 { finishHandoff() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, self.handoff != nil else { return }
                if kill(pid, 0) != 0 { self.finishHandoff() } else { NSApp.terminate(nil) }
            }
            return
        }
        startSession()
    }

    private func finishHandoff() {
        guard let handoff else { return }
        handoff.cancel()
        self.handoff = nil
        handoffPort = nil
        guard handoffApproved else {
            NSApp.terminate(nil)
            return
        }
        startSession()
    }

    private func startSession() {
        if let id = Bundle.main.bundleIdentifier,
            let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .first(where: {
                    $0.processIdentifier != getpid() && $0.processIdentifier != predecessor?.pid && !$0.isTerminated
                })
        {
            other.activate()
            NSApp.terminate(nil)
            return
        }
        model = autoreleasepool { AppModel() }
        model.memoryCleanup.start()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        item(menu, "Open Keyloom", #selector(showWindow))
        menu.delegate = self
        menu.addItem(commands)
        noticeItem = item(menu, "", #selector(settings))
        cancelItem = item(menu, "Stop macro", #selector(stopMacro))
        runningItem = item(menu, "", #selector(toggle))
        item(menu, "Settings…", #selector(settings))
        menu.addItem(.separator())
        item(menu, "Restart in Menu Bar", #selector(restartInMenuBar))
        item(menu, "Quit Keyloom", #selector(quit))
        statusItem.menu = menu
        model.onStatus = { [weak self] in self?.updateStatus() }
        updateStatus()
        let launch = NSAppleEventManager.shared().currentAppleEvent
        if menuOnly
            || launch?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
                == OSType(keyAELaunchedAsLogInItem)
        {
            NSApp.setActivationPolicy(.accessory)
        } else {
            showWindow()
            if CommandLine.arguments.contains("--live-check") {
                model.select(.diagnostics)
                if NSApp.isActive, NSApp.keyWindow != nil { model.runLiveCheck() } else { startCheckOnFocus = true }
            }
        }
    }

    private var startCheckOnFocus = false
    func windowDidBecomeKey(_ notification: Notification) {
        if startCheckOnFocus {
            startCheckOnFocus = false
            DispatchQueue.main.async { [weak self] in self?.model.runLiveCheck() }
        }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        let front = NSWorkspace.shared.frontmostApplication
        let items = model.rules.filter {
            $0.enabled && !$0.remap && ($0.scope.isEmpty || $0.scope == front?.bundleIdentifier)
        }
        commands.isHidden =
            !model.active || items.isEmpty || front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        guard !commands.isHidden else { return }
        let list = NSMenu()
        for (title, rules) in Dictionary(grouping: items, by: { $0.group.isEmpty ? "Other shortcuts" : $0.group })
            .sorted(by: { $0.key < $1.key })
        {
            let group = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let members = NSMenu()
            for rule in rules {
                item(members, rule.name, #selector(runMacro(_:))).representedObject =
                    rule.id
            }
            group.submenu = members
            list.addItem(group)
        }
        commands.submenu = list
    }
    func menuDidClose(_ menu: NSMenu) {
        // Give the selected item a chance to dispatch before releasing its submenu.
        DispatchQueue.main.async { [weak self] in self?.commands.submenu = nil }
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(restartInMenuBar) {
            return model.canRestartInMenuBar && NSApp.modalWindow == nil
        }
        return true
    }
    @objc private func restartInMenuBar() {
        guard NSApp.modalWindow == nil else { return }
        model.reopen(menuOnly: true)
    }
    @objc private func runMacro(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { model.runCommand(id) }
    }

    private func updateStatus() {
        let symbol = model.hasProblem ? "exclamationmark.triangle" : (model.active ? "command" : "pause.circle")
        if statusSymbol != symbol {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Keyloom")
            image?.isTemplate = true
            statusItem.button?.image = image
            statusSymbol = symbol
        }
        statusItem.button?.toolTip = "Keyloom · " + (model.attention ?? model.status)
        runningItem.title = model.canPause ? "Pause Keyloom" : "Start Keyloom"
        noticeItem.title = String((model.attention ?? "").prefix(85))
        noticeItem.isHidden = !model.hasProblem
        cancelItem.isHidden = !model.runningMacro
    }

    @discardableResult
    private func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
        let child = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        child.target = self
        return child
    }
    private func menuBar() {
        let main = NSMenu()
        func group(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            let parent = main.addItem(withTitle: title, action: nil, keyEquivalent: "")
            parent.submenu = menu
            return menu
        }
        let app = group("Keyloom")
        item(app, "Settings…", #selector(settings), ",")
        item(app, "Restart in Menu Bar", #selector(restartInMenuBar))
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Keyloom", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        item(app, "Quit Keyloom", #selector(quit), "q")
        let file = group("File")
        item(file, "New Macro", #selector(newMacro), "n")
        item(file, "New Key Remap", #selector(newRemap), "n").keyEquivalentModifierMask = [.command, .shift]
        file.addItem(.separator())
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = group("Edit")
        for (label, selector, key) in [
            ("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"),
            ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: label, action: Selector(selector), keyEquivalent: key)
        }
        item(edit, "Find Rule", #selector(search), "f")
        let window = group("Window")
        item(window, "Show Keyloom", #selector(showWindow), "0")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = window
        NSApp.mainMenu = main
    }

    static func makeWindow(_ model: AppModel) -> NSWindow {
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1130, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.title = "Keyloom"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 820, height: 560)
        panel.contentView = NSHostingView(rootView: HomeView(model: model))
        panel.center()
        return panel
    }

    @objc private func showWindow() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if !editorLoaded {
            menuBar()
            editorLoaded = true
        }
        if window == nil {
            model.activateWindow()
            let panel = Self.makeWindow(model)
            panel.delegate = self
            panel.setFrameAutosaveName("KeyloomLibraryWindow")
            window = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(nil)
    }
    func windowWillClose(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        window.contentView = nil
        window.delegate = nil
        self.window = nil
        model.libraryClosed()
        NSApp.hide(nil)
        NSApp.setActivationPolicy(.accessory)
        if !quitting { model.scheduleMenuBarReturn() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard model != nil else { return false }
        showWindow()
        return true
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        if window != nil { model?.activateWindow() }
        if startCheckOnFocus && NSApp.keyWindow != nil { windowDidBecomeKey(notification) }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting, let model else { return .terminateNow }
        do {
            try model.close()
            quitting = true
            return .terminateNow
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not confirm that all keys were restored."
            alert.informativeText = error.localizedDescription + " Reopen Keyloom to retry cleanup."
            alert.addButton(withTitle: "Retry")
            alert.addButton(withTitle: "Quit anyway")
            if alert.runModal() == .alertSecondButtonReturn { return .terminateNow }
            do {
                try model.close()
                return .terminateNow
            } catch {
                model.message = error.localizedDescription
                showWindow()
                return .terminateCancel
            }
        }
    }
    @objc private func newMacro() {
        showWindow()
        if model.draft == nil { model.new(false) }
    }
    @objc private func newRemap() {
        showWindow()
        if model.draft == nil { model.new(true) }
    }
    @objc private func toggle() {
        model.toggleRunning()
        if model.permissionGuide != nil { showWindow() }
    }
    @objc private func stopMacro() { model.cancelMacro() }
    @objc private func search() {
        showWindow()
        if model.section == .settings || model.section == .diagnostics { model.select(.all) }
        DispatchQueue.main.async { [weak self] in self?.model.focusSearch.toggle() }
    }
    @objc private func settings() {
        showWindow()
        model.select(.settings)
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
