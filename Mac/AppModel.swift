import AppKit
import ApplicationServices
import Carbon.HIToolbox
import IOKit.hid
import SwiftUI

enum SectionID: String, CaseIterable {
    case all = "All rules"
    case macros = "Macros"
    case global = "Global"
    case app = "Applications"
    case remaps = "Key remaps"
    case templates = "Templates"
    case settings = "Settings"
    case smart = "Smart groups"
    case diagnostics = "Diagnostics"
    var symbol: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .macros: return "bolt"
        case .global: return "globe"
        case .app: return "macwindow"
        case .remaps: return "arrow.left.arrow.right"
        case .templates: return "square.on.square"
        case .settings: return "gearshape"
        case .diagnostics: return "stethoscope"
        case .smart: return "folder.badge.gearshape"
        }
    }
}

struct Draft: Identifiable {
    let id = UUID()
    var rule: Rule
    var revision: String
    var original: Rule? = nil
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var snapshot: Snapshot? { didSet { countGroups() } }
    @Published private(set) var active = false
    @Published var section = SectionID.all
    @Published var search = ""
    @Published var appFilter = ""
    @Published var selectedID: String?
    @Published var historyEnabled = UserDefaults.standard.bool(forKey: "clipHistory")
    let clips: Clips
    private let tools = CommandPanel()
    private let quick = QuickRecorder()
    private var recents: [pid_t] = []
    @Published var groups: [SmartGroup] = [] { didSet { countGroups() } }
    private(set) var groupCounts = [String: Int]()
    private func countGroups() {
        groupCounts.removeAll(keepingCapacity: true)
        for group in groups { groupCounts[group.id] = rules.lazy.filter(group.matches).count }
    }
    @Published var groupDraft: SmartGroup?
    var groupsUnavailable = false
    @Published var draft: Draft?
    @Published var pendingRemoval: Rule?
    @Published var message: String?
    @Published var disconnected: [String] = []
    let liveCheck = LiveCheck()
    private var libraryVisible = false
    private(set) var libraryGeneration = 0
    private var automaticRestart: Task<Void, Never>?
    @Published var diagnosis: Doctor?
    @Published var trusted = false
    @Published var screenRecording = false
    @Published var inputMonitoring = "unknown"
    @Published var devices: [Keyboard] = []
    @Published var focusSearch = false
    @Published private(set) var preview: Rule?
    @Published private(set) var runningMacro = false
    var onStatus: (() -> Void)?
    let store: Store
    let isolated: Bool
    private let hardware: Hardware
    private let tap = KeyTap()
    private let runner = Runner()
    private var debugging: DebugSession?
    private let palette = Palette()
    private(set) lazy var memoryCleanup = MemoryCleanup(palette: palette)
    private var frontApp: NSRunningApplication?
    private let hotplug = KeyboardChanges()
    private var watcher: DispatchSourceFileSystemObject?
    private var observers = [NSObjectProtocol]()
    private var refreshItem: DispatchWorkItem?
    private var retry: DispatchWorkItem?
    private var revert: DispatchWorkItem?
    private var pendingRevision: String?
    private let port = AgentPort()
    @Published var agentControl = false
    @Published var permissionGuide: AccessKind?
    @Published var posting = false
    private var accessRefresh: Timer?
    private var accessDeadline = Date.distantPast
    private var listenerRetry: DispatchWorkItem?
    private var failCount = 0
    private var previewDraft: Draft?
    private var fileError: String?
    private var tapError: String?
    private var deviceError: String?
    private var hardwareWanted = false
    private var wantsToRun = false
    private var shouldStartOnEnable: Bool {
        !UserDefaults.standard.bool(forKey: "explicitPause")
            && !rules.contains { $0.id.hasPrefix("km-") || $0.id.hasPrefix("ke-") }
    }
    var rules: [Rule] { snapshot?.library.rules ?? [] }
    var enabled: Int { rules.filter(\.enabled).count }
    var attention: String? { message ?? fileError ?? deviceError ?? tapError ?? hardware.warning }
    var status: String {
        if attention != nil { return active ? "Check rules" : "Needs attention" }
        if active { return "Running" }
        return wantsToRun ? "Waiting" : "Paused"
    }
    var canPause: Bool { active || wantsToRun }
    var hasProblem: Bool { attention != nil }

    init(store: Store = Store(), isolated: Bool = false) {
        self.store = store
        clips = Clips(store: store)
        self.isolated = isolated
        hardware = Hardware(store: store)
        do { snapshot = try store.load() } catch { fileError = error.localizedDescription }
        do { groups = try SmartGroup.load(store: store) } catch {
            groupsUnavailable = true
            message = "Could not load smart groups. The saved file is unchanged."
        }
        countGroups()
        guard !isolated else { return }
        liveCheck.changed = { [weak self] in self?.updateStatus() }
        tap.onCancelRecording = { [weak self] in self?.quick.cancel() }
        tools.failure = { [weak self] message in
            self?.message = message
            self?.updateStatus()
        }
        quick.failed = tools.failure
        quick.changed = { [weak self] running in
            self?.runningMacro = running
            self?.onStatus?()
        }
        tap.onTrigger = { [weak self] index in self?.trigger(index) }
        tap.onFailure = { [weak self] in
            self?.quick.cancel()
            self?.clips.monitor(false)
            self?.tapError = "Shortcut listener interrupted. Check Accessibility."
            self?.retryListener()
            self?.updateStatus()
        }
        runner.failure = { [weak self] error in
            self?.message = error
            self?.updateStatus()
        }
        runner.changed = { [weak self] running in
            self?.runningMacro = running
            self?.onStatus?()
        }
        hotplug.changed = { [weak self] in
            if self?.liveCheck.testingPad == true { self?.liveCheck.stop() }
            if self?.libraryVisible == true { self?.devices = Hardware.devices() }
            if self?.hardwareWanted == true { self?.syncHardware() } else { self?.updateStatus() }
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                MainActor.assumeIsolated {
                    self?.focus(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
                }
            })
        observers.append(
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.sync() }
            })
        focus(NSWorkspace.shared.frontmostApplication)
        wantsToRun = enabled > 0 && UserDefaults.standard.bool(forKey: "started")
        watchLibrary()
        sync()
        do {
            try port.listen { [weak self] args in
                MainActor.assumeIsolated { self?.agentRequest(args) ?? .init(error: "Keyloom is closing.") }
            }
        } catch { message = error.localizedDescription }
    }
    private func updateStatus() {
        active = wantsToRun && (tap.running || hardware.installed > 0)
        onStatus?()
        guard !isolated else { return }
        if libraryVisible, section == .diagnostics, let snapshot {
            diagnosis = Doctor(snapshot: snapshot, live: record(), keyboards: devices)
        }
    }
    private func record(_ current: AccessState? = nil) -> LiveStatus {
        let state = current ?? access
        return LiveStatus(
            pid: ProcessInfo.processInfo.processIdentifier, state: status,
            revision: snapshot?.revision, macrosActive: tap.running, keyboardsMapped: hardware.installed,
            accessibility: state.accessibility, inputMonitoring: state.input,
            lastError: attention == nil ? nil : "Check Keyloom.",
            screenRecording: state.screen, mappedDeviceIDs: hardware.mappedIDs.sorted(),
            liveTests: liveCheck.results.isEmpty ? nil : liveCheck.results, agentControl: agentControl,
            appPath: Bundle.main.bundlePath,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            posting: state.posting)
    }
    private func agentRequest(_ args: [String]) -> AgentPort.Reply {
        if args == ["status"] {
            return .init(live: record(AccessState.current()))
        }
        guard agentControl, !isolated else {
            return .init(error: "Allow local agent control for this session in Keyloom Settings.")
        }
        if args == ["stop"] {
            liveCheck.stop()
            cancelMacro()
        } else if args == ["pause"] {
            liveCheck.stop()
            if canPause { toggleRunning() }
            if deviceError != nil { return .init(error: "Check restoration in Keyloom.") }
        } else {
            guard let snapshot, !liveCheck.running, permissionGuide == nil, groupDraft == nil, preview == nil,
                draft == nil, debugging == nil,
                !runningMacro, !tools.visible, !quick.recording, NSApp.modalWindow == nil
            else {
                return .init(error: "Keyloom is busy or has no usable library.")
            }
            guard (try? store.bytes()).map(Snapshot.digest) == snapshot.revision else {
                return .init(error: "Library changed. Read snapshot again.")
            }
            checkPermissions()
            if args == ["live-check"] {
                guard !canPause, section == .diagnostics, NSApp.isActive else {
                    return .init(error: "Pause and bring Keyloom Diagnostics to the front.")
                }
                runLiveCheck()
                if !liveCheck.running { return .init(error: "Live check could not start.") }
            } else if args == ["start", "--expect", snapshot.revision] {
                let report = Doctor(snapshot: snapshot, live: record(), keyboards: Hardware.devices())
                guard enabled > 0, report.conflicts.isEmpty,
                    report.requiredPermissions.allSatisfy({ report.permissions[$0] == "granted" })
                else { return .init(error: "Check permissions, conflicts and enabled rules with doctor.") }
                if !canPause {
                    setRunning(true)
                    sync()
                }
                if !active || tapError != nil || deviceError != nil {
                    setRunning(false)
                    sync()
                    return .init(error: "Start failed. Open Diagnostics.")
                }
            } else if args.count == 6, args[0] == "run", args[2] == "--expect", args[3] == snapshot.revision,
                args[4] == "--app"
            {
                guard active, tap.running, trusted, posting, !IsSecureEventInputEnabled(),
                    let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == args[5],
                    app.processIdentifier != getpid(),
                    let rule = rules.first(where: { $0.id == args[1] && $0.enabled && !$0.remap }),
                    rule.scope.isEmpty || rule.scope == args[5], rule.missing == nil,
                    !rule.actions.contains(where: { $0.kind == "quick" })
                else {
                    return .init(
                        error:
                            "Check the active app, focused input, enabled macro and access. Recording requires the UI.")
                }
                let id = rule.id
                let revision = snapshot.revision
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.agentControl, self.snapshot?.revision == revision, app.isActive,
                        !IsSecureEventInputEnabled()
                    else { return }
                    self.runCommand(id)
                }
            } else {
                return .init(error: "Invalid control request or stale revision. Read snapshot and help.")
            }
        }
        return .init(live: record(), accepted: true)
    }
    func debug(_ rule: Rule, test: Int? = nil) {
        guard !isolated, let snapshot, let i = rules.firstIndex(of: rule), !rule.remap,
            !rule.actions.isEmpty, !rule.actions.contains(where: \.interactive), !runningMacro
        else { return }
        debugging?.close()
        tools.close()
        palette.hide()
        tap.dismissPage()
        let session = DebugSession(rule: rule, plan: snapshot.plan[i], canStep: active && rule.enabled)
        debugging = session
        session.show(test: test, previous: runner.previous) { [weak self] in self?.debugging = nil }
    }
    func dismissDebugger() { debugging?.close() }
    func runCommand(_ id: String) {
        guard let index = rules.firstIndex(where: { $0.id == id && $0.enabled && !$0.remap }) else { return }
        tap.dismissPage()
        trigger(index)
    }
    private func trigger(_ index: Int) {
        palette.hide()
        guard !IsSecureEventInputEnabled(), debugging == nil, active, let snap = snapshot,
            let front = NSWorkspace.shared.frontmostApplication,
            front.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        if index >= Router.replay {
            let i = index - Router.replay
            guard snap.plan.indices.contains(i), !runningMacro else { return }
            quick.play(rules[i], binding: snap.plan[i], target: front)
        } else if index >= Router.page {
            let first = index - Router.page
            guard tap.isOpen(first), rules.indices.contains(first) else { return }
            guard let members = snap.palettes[first] else {
                tap.dismissPage()
                return
            }
            palette.show(members, revision: snap.revision) { [weak self] rule in
                guard let self, self.tap.isOpen(first) else { return }
                self.palette.hide()
                self.tap.dismissPage()
                if let rule, front.isActive { self.runCommand(rule.id) }
            }
        } else if snap.plan.indices.contains(index) {
            let binding = snap.plan[index]
            let rule = rules[index]
            guard rule.scope.isEmpty || rule.scope == front.bundleIdentifier else { return }
            if runningMacro && !quick.recording { return }
            if binding.steps.count == 1, let op = binding.steps.first?.op {
                do { if try interactive(op, rule: rule, binding: binding, front: front) { return } } catch {
                    message = error.localizedDescription
                    updateStatus()
                    return
                }
            }
            runner.start(binding, scope: rule.scope, initial: front)
        }
    }
    private func focus(_ app: NSRunningApplication?) {
        if liveCheck.running && !liveCheck.testingPad && app?.processIdentifier != getpid() { liveCheck.stop() }
        palette.hide()
        if app?.processIdentifier != frontApp?.processIdentifier {
            if quick.recording { quick.cancel() }
            tools.close()
        }
        if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
            frontApp?.processIdentifier != app.processIdentifier
        {
            if let prior = frontApp?.processIdentifier {
                recents.removeAll { $0 == prior }
                recents.insert(prior, at: 0)
                recents = Array(recents.prefix(90))
            }
            runner.previous = frontApp
            frontApp = app
        }
        hardware.focus(app?.bundleIdentifier ?? "")
        tap.focus(
            scope: app?.bundleIdentifier ?? "",
            skip: app?.processIdentifier == ProcessInfo.processInfo.processIdentifier)
    }
    private func watchLibrary() {
        do { try store.prepare() } catch {
            message = error.localizedDescription
            return
        }
        let fd = open(store.directory.path, O_EVTONLY)
        guard fd >= 0 else {
            message = "Could not watch for changes. Reopen Keyloom after editing rules externally."
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        source.setCancelHandler { Darwin.close(fd) }
        source.setEventHandler { [weak self] in
            self?.refreshItem?.cancel()
            let item = DispatchWorkItem { [weak self] in self?.reload() }
            self?.refreshItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
        }
        watcher = source
        source.resume()
    }
    func reload() {
        do {
            let next = try store.changed(since: snapshot?.revision)
            if fileError != nil {
                fileError = nil
                updateStatus()
            }
            guard let next else { return }
            clearPreview()
            snapshot = next
            message = nil
            if enabled == 0 { setRunning(false) }
            sync()
        } catch {
            fileError =
                (snapshot == nil ? "Cannot read the library. " : "Keeping the last valid rules. ")
                + error.localizedDescription
            updateStatus()
        }
    }

    private func retryListener() {
        listenerRetry?.cancel()
        guard wantsToRun, failCount < 3 else { return }
        let delay = [0.5, 2.0, 5.0][failCount]
        failCount += 1
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.wantsToRun, !self.tap.running else { return }
            self.checkAccess()
            guard self.trusted && self.posting else {
                self.updateStatus()
                return
            }
            do {
                try self.tap.start()
                self.tapError = nil
                self.clips.monitor(self.historyEnabled)
            } catch {
                self.tapError = error.localizedDescription
                self.retryListener()
            }
            self.updateStatus()
        }
        listenerRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    private func checkAccess() {
        guard !isolated else { return }
        let access = AccessState.current()
        if access.accessibility != trusted { trusted = access.accessibility }
        if access.posting != posting { posting = access.posting }
        if access.screen != screenRecording { screenRecording = access.screen }
        if access.input != inputMonitoring { inputMonitoring = access.input }
    }
    func checkPermissions() {
        let before = access
        checkAccess()
        if before != access && wantsToRun && !runningMacro && preview == nil {
            if trusted && posting && !tap.running && rules.contains(where: { $0.enabled && !$0.remap }) {
                do {
                    try tap.start()
                    tapError = nil
                    clips.monitor(historyEnabled)
                } catch { tapError = error.localizedDescription }
            }
            if !trusted || !posting {
                tap.stop()
                clips.monitor(false)
                tapError = "Check Accessibility."
            }
            if hardwareWanted
                && (before.input != inputMonitoring || before.accessibility != trusted || before.posting != posting)
            {
                syncHardware()
            }
        }
        updateStatus()
    }
    var access: AccessState {
        .init(accessibility: trusted, input: inputMonitoring, screen: screenRecording, posting: posting)
    }
    func watchAccess() {
        guard !isolated else { return }
        accessDeadline = Date().addingTimeInterval(120)
        guard accessRefresh == nil else { return }
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.permissionGuide != nil, self.accessDeadline > Date() else {
                    timer.invalidate()
                    self?.accessRefresh = nil
                    return
                }
                if AccessState.current() != self.access { self.checkPermissions() }
            }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        accessRefresh = timer
    }
    func confirmMouseTest(_ id: String) {
        guard !isolated, !liveCheck.running, !runningMacro, preview == nil else { return }
        let confirm = NSAlert()
        confirm.messageText = "Ready to test the side buttons?"
        let pause = canPause
        confirm.informativeText =
            (pause ? "Keyloom will pause. " : "")
            + "Press and release each assigned button once. Output is muted for up to 45 seconds, even if you switch apps. The timer starts when you confirm. Choose Start afterward to resume your shortcuts."
        confirm.addButton(withTitle: pause ? "Pause & Test" : "Begin Test")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        if canPause { toggleRunning() }
        guard !canPause, deviceError == nil else { return }
        runLiveCheck(device: id)
    }
    func runLiveCheck(device: String? = nil) {
        guard !isolated, !canPause, preview == nil, let snapshot, section == .diagnostics else { return }
        dismissDebugger()
        refreshDiagnosis()
        guard let diagnosis else { return }
        if let device {
            liveCheck.testMouse(device, state: snapshot, report: diagnosis, hardware: hardware)
        } else {
            liveCheck.run(snapshot, report: diagnosis)
        }
    }
    func refreshDiagnosis() {
        guard !isolated else { return }
        checkPermissions()
        devices = Hardware.devices()
        updateStatus()
    }
    func libraryClosed() {
        cancelAutomaticRestart()
        libraryVisible = false
        liveCheck.stop()
        dismissDebugger()
        finishPreview(false)
        diagnosis = nil
        devices = []
        refreshAppNames()
        observeDevices()
    }
    func activateWindow() {
        if !libraryVisible {
            cancelAutomaticRestart()
            libraryVisible = true
            if section == .diagnostics || section == .settings {
                devices = Hardware.devices()
                observeDevices()
            }
        }
        refreshAppNames()
        countGroups()
        guard !isolated else { return }
        checkPermissions()
        if wantsToRun && (tapError != nil || (rules.contains { $0.enabled && !$0.remap } && !trusted)) {
            sync()
        } else if deviceError != nil {
            syncHardware()
        } else {
            updateStatus()
        }
    }
    func edit(_ rule: Rule) {
        if rule.remap && !isolated { devices = Hardware.devices() }
        draft = Draft(rule: rule, revision: snapshot?.revision ?? "", original: rules.first { $0.id == rule.id })
    }
    func new(_ remap: Bool) {
        var rule = Rule.blank(remap: remap)
        if !remap && section == .app { rule.scope = appFilter }
        edit(rule)
    }
    func copy(_ rule: Rule) {
        var new = rule
        new.id = UUID().uuidString.lowercased()
        new.enabled = false
        if rules.contains(where: { $0.name == rule.name }) { new.name += " copy" }
        edit(new)
    }
    func select(_ page: SectionID, app: String = "") {
        if liveCheck.running { liveCheck.stop() }
        selectedID = nil
        appFilter = app
        search = ""
        section = page
        if !isolated {
            if page == .settings || page == .diagnostics { refreshDiagnosis() }
            observeDevices()
        }
    }
    func matching(_ page: SectionID) -> [Rule] {
        if page == .smart, let group = selectedGroup { return rules.filter(group.matches) }
        return rules.filter {
            page == .all || (page == .macros && !$0.remap) || (page == .remaps && $0.remap)
                || (page == .global && !$0.remap && $0.scope.isEmpty)
                || (page == .app && $0.scope == appFilter && !$0.remap)
        }
    }
    private func replacing(_ rule: Rule) -> Library {
        var list = rules
        if let index = list.firstIndex(where: { $0.id == rule.id }) {
            list[index] = rule
        } else {
            list.insert(rule, at: 0)
        }
        return Library(rules: list)
    }
    func save(_ rule: Rule, revision: String, original: Rule? = nil) throws {
        guard !isolated, let snapshot else { throw Problem("Check the rule library before saving.") }
        let current = rules.first { $0.id == rule.id }
        guard snapshot.revision == revision || original == current else {
            throw Problem("This rule changed elsewhere. Copy your edits before reopening it.")
        }
        let library = replacing(rule)
        if rule.remap && rule.enabled && (wantsToRun || shouldStartOnEnable)
            && (current?.enabled != true || current?.trigger != rule.trigger || current?.target != rule.target
                || current?.device != rule.device || current?.hold != rule.hold || current?.holdMS != rule.holdMS
                || current?.scope != rule.scope)
        {
            let trial = try Snapshot(Store.encode(library), decoded: library)
            retry?.cancel()
            do {
                let offline = try hardware.sync(trial)
                if offline.contains(rule.device) { throw Problem("Connect that keyboard to test this remap.") }
            } catch {
                syncHardware()
                throw error
            }
            previewDraft = draft.map { Draft(rule: rule, revision: snapshot.revision, original: $0.original) }
            preview = rule
            pendingRevision = snapshot.revision
            let timeout = DispatchWorkItem { [weak self] in self?.finishPreview(false) }
            revert = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
            return
        }
        try commit(library, revision: snapshot.revision, enable: rule.enabled)
    }
    private func clearPreview() {
        revert?.cancel()
        revert = nil
        preview = nil
        previewDraft = nil
        pendingRevision = nil
    }
    func finishPreview(_ keep: Bool) {
        guard let rule = preview, let revision = pendingRevision else { return }
        let recovery = previewDraft
        clearPreview()
        if keep {
            do {
                try commit(replacing(rule), revision: revision, enable: true)
                return
            } catch { message = error.localizedDescription }
        }
        syncHardware()
        if let recovery { draft = recovery }
    }
    func toggle(_ rule: Rule) {
        var changed = rule
        changed.enabled.toggle()
        do { try save(changed, revision: snapshot?.revision ?? "") } catch {
            message = error.localizedDescription
            updateStatus()
        }
    }
    func remove(_ rule: Rule) {
        guard rules.contains(rule) else {
            message = "The rule has changed. Review it before deleting."
            return
        }
        do {
            try commit(
                Library(rules: rules.filter { $0.id != rule.id }), revision: snapshot?.revision ?? "", enable: false)
        } catch { message = error.localizedDescription }
    }
    private func commit(_ library: Library, revision: String, enable: Bool) throws {
        guard !isolated else { throw Problem("Preview is read-only.") }
        snapshot = try store.save(library, expecting: revision)
        message = nil
        fileError = nil
        if enabled == 0 { setRunning(false) } else if enable && shouldStartOnEnable { setRunning(true) }
        sync()
    }
    private func setRunning(_ run: Bool) {
        wantsToRun = run
        UserDefaults.standard.set(run, forKey: "started")
    }
    func toggleRunning() {
        guard !isolated else { return }
        if !canPause && enabled == 0 {
            message = "Turn on a rule to start Keyloom."
            updateStatus()
            return
        }
        clearPreview()
        let run = !canPause
        if run {
            checkAccess()
            if !access.allows(.accessibility)
                && rules.contains(where: {
                    $0.enabled && (!$0.remap || $0.target.hasPrefix("button") || !$0.hold.isEmpty)
                })
            {
                select(.settings)
                permissionGuide = .accessibility
                return
            }
            if !access.allows(.input) && rules.contains(where: { $0.enabled && $0.remap }) {
                select(.settings)
                permissionGuide = .input
                return
            }
        }
        if run, rules.contains(where: { $0.enabled && $0.id.hasPrefix("km-") }),
            !NSRunningApplication.runningApplications(withBundleIdentifier: "com.stairways.keyboardmaestro.engine")
                .isEmpty
        {
            let alert = NSAlert()
            alert.messageText = "Keyboard Maestro is also running"
            alert.informativeText =
                "Overlapping shortcuts can fire twice. Disable the original triggers before switching. Keyloom can now run the imported actions on its own."
            alert.addButton(withTitle: "Stay paused")
            alert.addButton(withTitle: "Start Keyloom")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        UserDefaults.standard.set(!run, forKey: "explicitPause")
        setRunning(run)
        message = nil
        sync()
    }
    func cancelMacro() {
        dismissDebugger()
        palette.hide()
        tap.dismissPage()
        tools.close()
        quick.cancel()
        runner.cancel()
        message = nil
        updateStatus()
    }
    func close() throws {
        cancelAutomaticRestart()
        agentControl = false
        accessRefresh?.invalidate()
        accessRefresh = nil
        listenerRetry?.cancel()
        liveCheck.stop()
        dismissDebugger()
        clearPreview()
        retry?.cancel()
        palette.hide()
        tap.dismissPage()
        tools.close()
        quick.cancel()
        runner.cancel()
        tap.stop()
        clips.monitor(false)
        do { try hardware.sync(nil) } catch {
            setRunning(false)
            hotplug.stop()
            deviceError = error.localizedDescription
            updateStatus()
            throw error
        }
        hotplug.stop()
        memoryCleanup.stop()
        watcher?.cancel()
        refreshItem?.cancel()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    private func sync() {
        listenerRetry?.cancel()
        failCount = 0
        if liveCheck.running { liveCheck.stop() }
        liveCheck.prepare(for: snapshot?.revision)
        dismissDebugger()
        guard !isolated else { return }
        checkAccess()
        palette.reset()
        tap.dismissPage()
        tools.close()
        quick.cancel()
        runner.cancel()
        tapError = nil
        hardwareWanted = wantsToRun && rules.contains(where: { $0.enabled && $0.remap })
        if wantsToRun, let snapshot, rules.contains(where: { $0.enabled && !$0.remap }) {
            tap.install(snapshot, scope: NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
            do {
                guard trusted && posting else { throw Problem("Allow Accessibility to listen and send keys.") }
                try tap.start()
            } catch { tapError = error.localizedDescription }
        } else {
            tap.stop()
        }
        clips.monitor(historyEnabled && wantsToRun && tap.running)
        if !wantsToRun { quick.cancel(clear: true) }
        observeDevices()
        syncHardware()
    }

    private func observeDevices() {
        if hardwareWanted || (libraryVisible && (section == .diagnostics || section == .settings)) {
            hotplug.watch()
        } else {
            hotplug.stop()
        }
    }
    private func syncHardware(attempt: Int = 0) {
        guard !isolated, preview == nil else { return }
        retry?.cancel()
        deviceError = nil
        do { try hardware.sync(hardwareWanted && wantsToRun ? snapshot : nil) } catch {
            deviceError = error.localizedDescription
        }
        disconnected = hardware.offline
        let delays = [0.5, 2.0, 5.0]
        if (deviceError != nil || !disconnected.isEmpty) && attempt < delays.count {
            let work = DispatchWorkItem { [weak self] in self?.syncHardware(attempt: attempt + 1) }
            retry = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delays[attempt], execute: work)
        }
        updateStatus()
    }
    private var relaunching = false
    private var canDiscardSession: Bool {
        !isolated && !agentControl && !quick.hasSessionData && clips.recent.isEmpty
            && draft == nil && groupDraft == nil && permissionGuide == nil && pendingRemoval == nil
            && fileError == nil && deviceError == nil
    }
    var canRestartInMenuBar: Bool {
        canDiscardSession && !runningMacro && preview == nil && !liveCheck.running
            && !tools.visible && debugging == nil && !tap.inputInProgress && !hardware.inputInProgress
    }
    var canAutoRestart: Bool {
        !libraryVisible && canRestartInMenuBar && NSApp.modalWindow == nil && attention == nil
    }
    private func cancelAutomaticRestart() {
        libraryGeneration &+= 1
        automaticRestart?.cancel()
        automaticRestart = nil
    }
    func scheduleMenuBarReturn() {
        guard !libraryVisible, canDiscardSession else { return }
        let generation = libraryGeneration
        automaticRestart?.cancel()
        automaticRestart = Task { [weak self] in
            // Allow a quick reopen. Give a held button, macro or chooser time to finish.
            for _ in 0..<90 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.libraryGeneration == generation, self.canDiscardSession else { return }
                guard self.canAutoRestart, !self.relaunching else { continue }
                self.reopen(menuOnly: true, closedGeneration: generation)
                return
            }
        }
    }
    func reopen(menuOnly: Bool = false, closedGeneration: Int? = nil) {
        func eligible() -> Bool {
            if let closedGeneration { return closedGeneration == libraryGeneration && canAutoRestart }
            if menuOnly { return canRestartInMenuBar && NSApp.modalWindow == nil }
            return !isolated && !runningMacro && preview == nil && !canPause && !liveCheck.running
        }
        guard !relaunching, eligible() else { return }
        if closedGeneration == nil { cancelAutomaticRestart() }
        let ticket = UUID()
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        config.arguments = [menuOnly ? "--menu-bar-after-quit" : "--after-quit", String(getpid()), ticket.uuidString]
        relaunching = true
        Task {
            defer { relaunching = false }
            do {
                let app = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
                guard app.processIdentifier != getpid(), app.bundleURL?.path == Bundle.main.bundlePath else {
                    throw Problem("Invalid replacement.")
                }
                let deadline = ContinuousClock.now + .seconds(3)
                while !app.isTerminated && ContinuousClock.now < deadline {
                    guard eligible() else {
                        app.terminate()
                        return
                    }
                    if let gate = AgentPort.handoffPort(ticket) {
                        guard AgentPort.authorize(gate) else { break }
                        NSApp.terminate(nil)
                        return
                    }
                    try await Task.sleep(for: .milliseconds(25))
                }
                throw Problem("Replacement did not respond.")
            } catch {
                if eligible() {
                    message = "Could not restart safely. Keyloom is still running."
                    updateStatus()
                }
            }
        }
    }
    func openPermission(_ kind: AccessKind) {
        guard !isolated else { return }
        watchAccess()
        kind.requestIfNeeded(access)
        if let url = kind.url { NSWorkspace.shared.open(url) }
    }
}

extension AppModel {
    func relink(_ original: String) {
        guard !isolated, let current = snapshot, !original.isEmpty else { return }
        guard !canPause else {
            message = "Pause Keyloom before changing an app for multiple rules."
            return
        }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.prompt = "Select replacement"
        picker.allowsMultipleSelection = false
        picker.canChooseFiles = true
        guard picker.runModal() == .OK, let url = picker.url, let id = Bundle(url: url)?.bundleIdentifier else {
            return
        }
        let library = current.library.retargeting(original, to: id)
        let count = zip(current.library.rules, library.rules).filter { $0 != $1 }.count
        guard count > 0 else {
            refreshAppNames()
            objectWillChange.send()
            return
        }
        let confirm = NSAlert()
        confirm.messageText = "Use \(url.deletingPathExtension().lastPathComponent) in \(count) rules?"
        confirm.informativeText =
            "This replaces \(original) with \(id) for shortcuts and app launches. Review any click coordinates before starting."
        confirm.addButton(withTitle: "Cancel")
        confirm.addButton(withTitle: "Update rules")
        guard confirm.runModal() == .alertSecondButtonReturn else { return }
        do {
            try commit(library, revision: current.revision, enable: false)
            refreshAppNames()
            if groups.contains(where: { $0.apps.contains(original) }) {
                var updated = groups
                for i in updated.indices where updated[i].apps.remove(original) != nil { updated[i].apps.insert(id) }
                do { try updateGroups(updated) } catch { message = "Rules updated. Check your saved group filters." }
            }
            if section == .app && appFilter == original { select(.app, app: id) }
        } catch { message = error.localizedDescription }
    }

    func setHistory(_ enabled: Bool) {
        guard !isolated else { return }
        historyEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "clipHistory")
        clips.monitor(enabled && active && tap.running)
    }
    private func paste(_ clip: Clip, into front: NSRunningApplication) throws {
        guard active, front.isActive else { throw Problem("The receiving app changed. Paste cancelled.") }
        try Runner.requireFocus(front)
        try clip.restore()
        let key = Step(op: "key", value: "", code: 9, flags: 1, delay: 0)
        runner.start(
            Compiled(
                id: "paste", slot: 2048, prefix: 2048, play: 2048, paletteOwner: 0, featureStep: 1, aliases: [],
                source: 0, destination: 0, steps: [key]),
            scope: "", initial: front)
    }
    private func clipChoices(_ front: NSRunningApplication, saved: Bool) throws {
        if !saved && !historyEnabled {
            let prompt = NSAlert()
            prompt.messageText = "Keep recent copies while Keyloom runs?"
            prompt.informativeText =
                "Up to 30 recent text or image clips stay in memory until you pause or quit. Marked private clips are skipped. Apps may leave sensitive content unmarked."
            prompt.addButton(withTitle: "Enable history")
            prompt.addButton(withTitle: "Cancel")
            guard prompt.runModal() == .alertFirstButtonReturn else { return }
            setHistory(true)
        }
        if !saved { clips.poll() }
        var items = saved ? try clips.saved() : clips.recent
        if !saved, let current = Clip.read(.general) { Clip.add(current, to: &items) }
        var choices = items.map { clip in
            CommandChoice(title: clip.name, detail: "Paste", symbol: saved ? "pin" : "clipboard") { [weak self] in
                try self?.paste(clip, into: front)
            }
        }
        if saved {
            for clip in items {
                choices.append(
                    CommandChoice(title: "Remove “" + clip.name + "”", symbol: "trash") { [weak self] in
                        let a = NSAlert()
                        a.messageText = "Remove this saved clip?"
                        a.addButton(withTitle: "Cancel")
                        a.addButton(withTitle: "Remove")
                        if a.runModal() == .alertSecondButtonReturn { try self?.clips.forget(clip) }
                    })
            }
        } else {
            choices.append(
                CommandChoice(title: "Browse saved clips", symbol: "pin") { [weak self] in
                    try self?.clipChoices(front, saved: true)
                })
        }
        choices.append(
            CommandChoice(title: "Save current clipboard…", symbol: "plus") { [weak self] in
                guard let clip = Clip.read(.general) else {
                    throw Problem("Copy a supported, non-private text or image first.")
                }
                let a = NSAlert()
                a.messageText = "Name this clip"
                a.informativeText = "Saved clips stay in your Keyloom folder on disk. Avoid confidential information."
                let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
                a.accessoryView = name
                a.window.initialFirstResponder = name
                a.addButton(withTitle: "Save")
                a.addButton(withTitle: "Cancel")
                if a.runModal() == .alertFirstButtonReturn {
                    let value = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty else { throw Problem("Give this clip a name.") }
                    try self?.clips.save(clip, as: value)
                }
            })
        tools.show(saved ? "Saved clips" : "Clipboard history", entries: choices)
    }
    private func interactive(_ op: String, rule: Rule, binding: Compiled, front: NSRunningApplication) throws -> Bool {
        switch op {
        case "quick": quick.toggle(rule, binding: binding, tap: tap)
        case "webSearch":
            tools.show("Search Google", entries: []) { [weak self] term in
                var url = URLComponents(string: "https://www.google.com/search")
                url?.queryItems = [URLQueryItem(name: "q", value: term)]
                guard let page = url?.url, NSWorkspace.shared.open(page) else {
                    self?.tools.failure?("Cannot open search.")
                    return
                }
            }
        case "findMacro":
            let choices = rules.filter { r in
                r.enabled && !r.remap && r.actions.first?.kind != "findMacro"
                    && (r.scope.isEmpty || r.scope == front.bundleIdentifier)
            }
            .map { entry in
                CommandChoice.macro(entry) { [weak self] in
                    guard front.isActive else { throw Problem("The active application changed.") }
                    self?.runCommand(entry.id)
                }
            }
            tools.show("Find a macro", entries: choices)
        case "history", "savedClips": try clipChoices(front, saved: op == "savedClips")
        case "switchApp", "switchWindow":
            let backwards = NSEvent.modifierFlags.contains(.shift)
            if tools.visible {
                tools.advance(backwards ? -1 : 1)
                return true
            }
            var items = op == "switchApp" ? Switcher.apps(front, recents: recents) : try Switcher.windows(front)
            if backwards { items.reverse() }
            tools.show(
                op == "switchApp" ? "Applications" : "Windows", entries: items,
                held: op == "switchApp" ? .command : .control)
        default: return false
        }
        return true
    }
}
