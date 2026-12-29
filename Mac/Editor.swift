import AppKit
import ServiceManagement
import SwiftUI

/// One monitor per editor, even when a macro has several Press keys steps.
@MainActor
private final class Recorder: ObservableObject {
    @Published var owner: UUID?
    @Published var warning = ""
    @Published var held = ""
    private var monitor: Any?
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        held = ""
        owner = nil
        warning = ""
    }
    func record(_ id: UUID, trigger: Bool, paletteKey: Bool, write: @escaping (String) -> Void) {
        let cancel = owner == id
        stop()
        if cancel { return }
        owner = id
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            guard let self else { return event }
            let flags = event.modifierFlags
            var parts: [String] = []
            if flags.contains(.control) { parts.append("ctrl") }
            if flags.contains(.option) { parts.append("opt") }
            if flags.contains(.shift) { parts.append("shift") }
            if flags.contains(.command) { parts.append("cmd") }
            if event.type == .flagsChanged {
                held = parts.joined(separator: "+")
                return event
            }
            guard let key = Engine.byCode[Int(event.keyCode)], !key.modifier else {
                warning = "Try another key."
                return nil
            }
            if (trigger || paletteKey) && key.name == "escape"
                && flags.intersection([.command, .control, .option]).isEmpty
            {
                stop()
                return nil
            }
            if trigger && !key.function && flags.intersection([.command, .control, .option]).isEmpty {
                warning = "Include ⌘, ⌥ or ⌃, or use a function key."
                return nil
            }
            write((parts + [key.name]).joined(separator: "+"))
            stop()
            return nil
        }
    }
}

private struct Capture: View {
    @Binding var spec: String
    var trigger: Bool
    var paletteKey = false
    @EnvironmentObject var recorder: Recorder
    @ViewState private var id = UUID()
    var body: some View {
        let active = recorder.owner == id
        VStack(alignment: .leading, spacing: 4) {
            Button {
                recorder.record(id, trigger: trigger, paletteKey: paletteKey) { spec = $0 }
            } label: {
                HStack(spacing: 9) {
                    if active {
                        Circle().fill(Color.red).frame(width: 7, height: 7)
                        if recorder.held.isEmpty {
                            Text("Press keys…").foregroundStyle(Color.accentInk)
                        } else {
                            Text(shortcutLabel(recorder.held)).font(
                                .system(size: 16, weight: .medium, design: .rounded)
                            ).foregroundStyle(Color.accentInk)
                        }
                    } else if !spec.isEmpty {
                        Caps(spec: spec)
                    } else {
                        Image(systemName: "keyboard").foregroundStyle(Color.accentInk)
                    }
                    if trigger { Spacer(minLength: 3) }
                    Divider().frame(height: 18)
                    Text(active ? "Cancel" : (spec.isEmpty ? "Record shortcut" : "Record")).font(
                        .system(size: 12, weight: .semibold)
                    ).foregroundStyle(Color.accentInk)
                }.padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: 38)
                    .background(Color.iris.opacity(active ? 0.1 : 0.045), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10).strokeBorder(
                            active ? Color.accentInk : Color.iris.opacity(0.2), lineWidth: active ? 1.5 : 1)
                    )
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).frame(maxWidth: trigger ? 290 : nil, alignment: .leading)
                .accessibilityLabel(active ? "Cancel recording" : "Record shortcut").accessibilityValue(
                    shortcutLabel(spec))
            if active && !recorder.warning.isEmpty { Text(recorder.warning).font(.caption) }
        }
        .onDisappear { if recorder.owner == id { recorder.stop() } }
    }
}

private struct KeyChoice: View {
    @Binding var value: String
    let label: String
    var allowButtons = false
    private static let groups: [(String, [Key])] = {
        let all = Engine.keys.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        return [
            ("Modifiers", all.filter(\.modifier)), ("Function keys", all.filter(\.function)),
            ("Letters and numbers", all.filter { $0.name.count == 1 }),
            ("Keypad", all.filter { $0.name.hasPrefix("keypad") }),
            (
                "Other keys",
                all.filter { !$0.modifier && !$0.function && $0.name.count > 1 && !$0.name.hasPrefix("keypad") }
            ),
        ]
    }()
    var body: some View {
        Menu {
            ForEach(["caps", "escape", "delete", "return", "space", "tab"], id: \.self) { key in
                Button(display(key)) { value = key }
            }
            Divider()
            if allowButtons {
                Menu("Mouse buttons") {
                    ForEach(4...32, id: \.self) { n in Button("Button \(n)") { value = "button\(n)" } }
                }
            }
            ForEach(Self.groups, id: \.0) { group in
                Menu(group.0) {
                    ForEach(group.1) { key in Button(key.label) { value = key.name } }
                }
            }
        } label: {
            Text(display(value)).font(.system(size: 15, weight: .medium))
        }.menuStyle(.borderlessButton).menuIndicator(.visible).tint(.primary)
            .accessibilityLabel(label).accessibilityValue(display(value))
            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 43)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.line))
    }
}

private struct AppChoice: View {
    @Binding var value: String
    var allApps: Bool = false
    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose app"
        if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier { value = id }
    }
    private var running: [String] {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier
        }
        return Set(apps.compactMap(\.bundleIdentifier)).sorted { appTitle($0) < appTitle($1) }
    }
    var body: some View {
        Menu {
            if allApps {
                Button("All apps") { value = "" }
                Divider()
            }
            ForEach(running, id: \.self) { id in Button(appTitle(id)) { value = id } }
            Divider()
            Button("Choose another app…") { choose() }
        } label: {
            HStack(spacing: 6) {
                if value.isEmpty { Image(systemName: "globe") } else { AppIcon(id: value, size: 20) }
                Text(value.isEmpty ? (allApps ? "All apps" : "Choose app…") : appTitle(value))
                    .lineLimit(1).truncationMode(.middle)
            }
        }.help(value.isEmpty ? "Choose an app" : value).frame(maxWidth: 230, alignment: .leading)
    }
}

private struct ReferencePreview: View {
    let value: String
    @ViewState private var image: CGImage?
    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Text("Choose image").font(.caption)
            }
        }.frame(maxWidth: 146, maxHeight: 36).onChange(of: value, initial: true) { _, new in
            image = (try? ReferenceImage(new))?.image
        }
    }
}

private struct ActionRow: View {
    @Binding var action: Action
    let number: Int
    let count: Int
    let move: (Int) -> Void
    let remove: () -> Void
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("\(number)").font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary).frame(width: 15)
            Menu {
                ForEach(Action.types, id: \.self) { kind in
                    Button(Action.make(kind).title) { if kind != action.kind { action = .make(kind) } }
                }
            } label: {
                Label(action.title, systemImage: action.icon)
            }.frame(width: 130, alignment: .leading).controlSize(.regular)
            Group {
                switch action.kind {
                case "app": AppChoice(value: $action.value)
                case "key": Capture(spec: $action.value, trigger: false)
                case "text":
                    TextEditor(text: $action.value).font(.body).frame(height: 62).padding(5)
                        .background(Color.surface, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.line)).accessibilityLabel(
                            "Text to type")
                case "url", "chrome": TextField("https://", text: $action.value).textFieldStyle(.roundedBorder)
                case "quick": Capture(spec: $action.value, trigger: true)
                case "clickAt", "dragFrom":
                    TextField(action.kind == "clickAt" ? "x,y,click count" : "x,y", text: $action.value).textFieldStyle(
                        .roundedBorder)
                case "imageClick":
                    ReferencePreview(value: action.value)
                    Button("Replace…") {
                        let chooser = NSOpenPanel()
                        chooser.allowedContentTypes = [.png, .tiff, .jpeg]
                        if chooser.runModal() == .OK, let file = chooser.url, let data = try? Data(contentsOf: file),
                            data.count <= 49152
                        {
                            let parts = action.value.components(separatedBy: ",")
                            let value = parts.prefix(3).joined(separator: ",") + "," + data.base64EncodedString()
                            if (try? ReferenceImage(value)) != nil { action.value = value } else { NSSound.beep() }
                        }
                    }
                case "previous": Text("Switch back").font(.callout)
                case "clipboard": TextField("Text to copy", text: $action.value).textFieldStyle(.roundedBorder)
                case "filter": Text(action.value).font(.callout)
                case "wait":
                    HStack {
                        TextField("300", text: $action.value).textFieldStyle(.roundedBorder).frame(width: 76)
                        Text("ms").foregroundStyle(.secondary)
                    }
                default: Text(action.summary).foregroundStyle(.secondary).font(.callout)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button("Move up") { move(-1) }.disabled(number <= 1)
                Button("Move down") { move(1) }.disabled(number >= count)
                Divider()
                Button("Remove action", role: .destructive) { remove() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(.secondary).help(
                "Move or remove this action"
            )
            .accessibilityLabel("Options for step \(number)")
        }.padding(.horizontal, 10).padding(.vertical, 9)
            .background(.primary.opacity(0.037), in: RoundedRectangle(cornerRadius: 9))
    }
}

extension Rule {
    func withPalette(_ enabled: Bool) throws -> Rule {
        var saved = self
        if enabled && leader.isEmpty { throw Problem("Record the shortcut that opens this palette.") }
        if !enabled { saved.leader = "" }
        return saved
    }
}

struct Editor: View {
    @ObservedObject var model: AppModel
    @ViewState private var rule: Rule
    @ViewState private var usesPalette: Bool
    @ViewState private var error = ""
    private let revision: String
    private let original: Rule?
    @StateObject private var recorder = Recorder()
    init(model: AppModel, draft: Draft) {
        self.model = model
        _rule = State(initialValue: draft.rule)
        _usesPalette = State(initialValue: !draft.rule.leader.isEmpty)
        revision = draft.revision
        original = draft.original
    }
    private var exists: Bool { original != nil }
    private var suggestedName: String {
        if rule.remap { return display(rule.trigger) + " to " + display(rule.target) }
        guard let first = rule.actions.first else { return "New macro" }
        if first.kind == "app" { return "Open " + appTitle(first.value) }
        return first.title + (rule.trigger.isEmpty ? "" : " with " + shortcutLabel(rule.trigger))
    }
    private var conflict: Rule? {
        if rule.trigger.isEmpty { return nil }
        return model.rules.first { other in
            guard other.enabled && other.id != rule.id && other.kind == rule.kind else { return false }
            if rule.remap {
                return other.trigger == rule.trigger
                    && (other.device == rule.device || other.device.isEmpty || rule.device.isEmpty)
            }
            return shortcutLabel(other.leader) == shortcutLabel(usesPalette ? rule.leader : "")
                && other.scope == rule.scope
                && shortcutLabel(other.trigger) == shortcutLabel(rule.trigger)
        }
    }
    private func save() {
        do {
            rule.name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if rule.name.isEmpty { rule.name = suggestedName }
            recorder.stop()
            try model.save(rule.withPalette(usesPalette), revision: revision, original: original)
            if model.section == .templates || (model.section == .macros && rule.remap)
                || (model.section == .remaps && !rule.remap)
            {
                model.select(.all)
            }
            if !model.matching(model.section).contains(where: { $0.id == rule.id }) { model.select(.all) }
            model.search = ""
            model.selectedID = rule.id
            model.draft = nil
        } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: rule.remap ? "arrow.left.arrow.right" : "bolt.fill").foregroundStyle(Color.iris)
                Text((exists ? "Edit " : "New ") + (rule.remap ? "key remap" : "macro")).font(.title3.bold())
                Spacer()
                Toggle("Enabled", isOn: $rule.enabled).toggleStyle(.switch).controlSize(.small)
            }.padding(.horizontal, 24).padding(.vertical, 18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    field("Name") {
                        TextField(suggestedName, text: $rule.name)
                            .accessibilityLabel("Rule name").textFieldStyle(.roundedBorder).controlSize(.large)
                    }
                    if !rule.remap {
                        HStack(alignment: .bottom, spacing: 18) {
                            field(usesPalette ? "Palette name" : "Group") {
                                TextField(usesPalette ? "Shortcuts" : "Optional group name", text: $rule.group)
                                    .textFieldStyle(.roundedBorder)
                            }
                            if rule.kind == "macro" {
                                Toggle("Use palette", isOn: $usesPalette).toggleStyle(.switch).controlSize(.small)
                                    .help("Open a group of shortcuts with one key combination.").onChange(
                                        of: usesPalette
                                    ) { _, _ in
                                        recorder.stop()
                                        error = ""
                                    }
                            }
                        }
                    }
                    if let other = conflict {
                        Label(
                            "Already used by “\(other.name)”. Only one can be enabled.",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.callout)
                    }
                    if rule.remap { remap } else { macro }
                }.padding(24)
            }
            if !error.isEmpty {
                Text(error).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 24).padding(.bottom, 12)
            }
            Divider()
            HStack {
                Text(
                    rule.enabled
                        ? (rule.remap ? "Try the change before keeping it." : "Shortcut available outside Keyloom.")
                        : "This rule is off."
                )
                .foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("Cancel") { model.draft = nil }.keyboardShortcut(.cancelAction).controlSize(.large)
                Button("Save rule", action: save).buttonStyle(FilledStyle()).keyboardShortcut(
                    .return, modifiers: .command)
            }.padding(.horizontal, 24).padding(.vertical, 16)
        }.frame(
            width: 570,
            height: min(
                rule.remap ? (rule.hold.isEmpty ? 472 : 600) : 654, (NSScreen.main?.visibleFrame.height ?? 760) - 74)
        ).background(Color.surface).tint(
            .iris
        )
        .environmentObject(recorder)
        .onDisappear { recorder.stop() }
        .onChange(of: rule.actions.count) { _, _ in recorder.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            recorder.stop()
        }
    }
    private func field<V: View>(_ label: String, @ViewBuilder content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.system(size: 13, weight: .semibold))
            content()
        }
    }
    private var remap: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 17) {
                field("When I press") { KeyChoice(value: $rule.trigger, label: "Original key") }
                Button {
                    let temp = rule.trigger
                    rule.trigger = rule.target
                    rule.target = temp
                } label: {
                    Image(systemName: "arrow.left.arrow.right").foregroundStyle(Color.iris)
                }
                .buttonStyle(.plain).padding(.top, 24).disabled(rule.target.hasPrefix("button")).help("Swap keys")
                .accessibilityLabel("Swap keys")
                field(rule.hold.isEmpty ? "Send instead" : "Tap") {
                    KeyChoice(value: $rule.target, label: "Replacement key", allowButtons: true)
                }
            }
            field("Keyboard") {
                Picker("Keyboard", selection: $rule.device) {
                    Text("All keyboards").tag("")
                    ForEach(model.devices) { device in Text(device.title).tag(device.id) }
                    if rule.device != "" && !model.devices.contains(where: { $0.id == rule.device }) {
                        Text("Disconnected · " + rule.device).tag(rule.device)
                    }
                }.labelsHidden().controlSize(.large)
                Text(
                    rule.hold.isEmpty
                        ? "Applies to this keyboard model across apps. Pause to restore keys."
                        : "USB mouse keypad only. Outside the chosen app, the original key passes through."
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle(
                "Use a different action when held",
                isOn: Binding(
                    get: { !rule.hold.isEmpty },
                    set: { on in
                        rule.hold = on ? (rule.target == "leftShift" ? "leftOpt" : "leftShift") : ""
                        rule.holdMS = on ? 250 : 0
                        if !on { rule.scope = "" }
                    })
            ).toggleStyle(.switch).controlSize(.small)
            if !rule.hold.isEmpty {
                HStack(spacing: 20) {
                    field("Hold") { KeyChoice(value: $rule.hold, label: "Hold output", allowButtons: true) }
                    field("In") { AppChoice(value: $rule.scope, allApps: true) }
                }
                HStack {
                    Text("Hold time")
                    Slider(
                        value: Binding(get: { Double(rule.holdMS) }, set: { rule.holdMS = Int($0) }),
                        in: 100...1000, step: 25
                    ).accessibilityLabel("Hold time")
                    Text("\(rule.holdMS) ms").monospacedDigit().frame(width: 72, alignment: .trailing)
                }
                Text(
                    "A second keypad button starts the hold. Modifiers only affect this keypad."
                ).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private var macro: some View {
        VStack(alignment: .leading, spacing: 19) {
            if rule.kind == "command" {
                field("Menu command") { Text(rule.group) }
            } else {
                if usesPalette {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(alignment: .top, spacing: 16) {
                            field("Open palette") { Capture(spec: $rule.leader, trigger: true) }
                            field("Then press (optional)") {
                                HStack {
                                    Capture(spec: $rule.trigger, trigger: false, paletteKey: true)
                                    if !rule.trigger.isEmpty {
                                        Button {
                                            recorder.stop()
                                            rule.trigger = ""
                                        } label: {
                                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain).help("Clear the second key").accessibilityLabel(
                                            "Clear the second key")
                                    }
                                }
                            }
                        }
                        Text("Use the same name, opening shortcut and app for every item. You can also click a tile.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    field("When I press") { Capture(spec: $rule.trigger, trigger: true) }
                }
                if !rule.alternates.isEmpty {
                    Text("Also " + rule.alternates.map(shortcutLabel).joined(separator: ", "))
                }
            }
            field("In") { AppChoice(value: $rule.scope, allApps: true) }
            field("Run these actions in order") {
                ForEach(Array(rule.actions.indices), id: \.self) { i in
                    ActionRow(
                        action: Binding(
                            get: { rule.actions.indices.contains(i) ? rule.actions[i] : .make("app") },
                            set: { if rule.actions.indices.contains(i) { rule.actions[i] = $0 } }),
                        number: i + 1, count: rule.actions.count,
                        move: { by in
                            recorder.stop()
                            if rule.actions.indices.contains(i + by) { rule.actions.swapAt(i, i + by) }
                        },
                        remove: {
                            recorder.stop()
                            rule.actions.remove(at: i)
                        })
                }
                Menu {
                    ForEach(Action.types, id: \.self) { kind in
                        Button {
                            rule.actions.append(.make(kind))
                        } label: {
                            Label(Action.make(kind).title, systemImage: Action.make(kind).icon)
                        }
                    }
                } label: {
                    Label("Add action", systemImage: "plus")
                }.fixedSize().disabled(rule.actions.count >= 32)
            }
        }
    }
}

struct Preferences: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var cleanup: MemoryCleanup
    @ViewState private var copied = false
    @ViewState private var atLogin = SMAppService.mainApp.status == .enabled
    init(model: AppModel) {
        self.model = model
        cleanup = model.memoryCleanup
    }
    private var cleanupHint: String {
        switch cleanup.scope {
        case .off: return "Let macOS manage memory on its own."
        case .keyloom: return "Release temporary icons and hidden palettes when your Mac runs low on memory."
        case .mac:
            if cleanup.requestFailed {
                return "macOS declined the last request. Keyloom can still clear its own caches."
            }
            return
                "Clear Keyloom caches when memory runs low. At critical pressure, also release memory apps marked as discardable."
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Settings").font(.system(size: 26, weight: .bold)).tracking(-0.6)
                if let message = model.attention {
                    Label(message, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                }
                row("Open at login", "Start quietly in the menu bar when you sign in.") {
                    Toggle(
                        "Open at login",
                        isOn: Binding(
                            get: { atLogin },
                            set: { value in
                                guard !model.isolated else { return }
                                do {
                                    if value {
                                        try SMAppService.mainApp.register()
                                    } else {
                                        try SMAppService.mainApp.unregister()
                                    }
                                    atLogin = SMAppService.mainApp.status == .enabled
                                    if SMAppService.mainApp.status == .requiresApproval {
                                        SMAppService.openSystemSettingsLoginItems()
                                    }
                                } catch { model.message = error.localizedDescription }
                            })
                    ).toggleStyle(.switch).labelsHidden()
                }
                row("Automatic memory cleanup", cleanupHint) {
                    Picker("Automatic memory cleanup", selection: $cleanup.scope) {
                        Text("Off").tag(MemoryCleanup.Scope.off)
                        Text("Keyloom only").tag(MemoryCleanup.Scope.keyloom)
                        Text("Keyloom + Mac").tag(MemoryCleanup.Scope.mac)
                    }.labelsHidden().fixedSize().disabled(model.isolated)
                }
                row(
                    "Clipboard history",
                    "Keep up to 30 recent clips in memory while running. Pause or switch off to clear them. Named clips are saved separately."
                ) {
                    Toggle(
                        "Clipboard history", isOn: Binding(get: { model.historyEnabled }, set: { model.setHistory($0) })
                    ).toggleStyle(.switch).labelsHidden()
                }
                row(
                    "Local agent control",
                    "Let any process in your login session start, pause or stop Keyloom and run enabled macros until you quit. Only enable this for trusted tools."
                ) {
                    Toggle("Local agent control", isOn: $model.agentControl).toggleStyle(.switch).labelsHidden()
                        .disabled(model.isolated)
                }
                AccessRows(model: model)
                Divider()
                if !model.devices.isEmpty {
                    DisclosureGroup("Connected keyboards (\(model.devices.count))") {
                        ForEach(model.devices) { device in Text(device.title).textSelection(.enabled).font(.callout) }
                    }
                }
                Text("Rules and automation").font(.headline)
                row("Rule library", "Saved as JSON on this Mac. Keep sensitive information out of your rules.") {
                    Button("Show in Finder") { NSWorkspace.shared.open(model.store.directory) }
                }
                row("Agent commands", "Validate a library or simulate a shortcut without sending keystrokes.") {
                    Button(copied ? "Copied" : "Copy help command") {
                        let path = Bundle.main.executablePath ?? ""
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "' help", forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    }
                }
                Divider()
                Text(
                    "Keyloom "
                        + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                        + "  ·  Blood engine"
                ).font(.caption).foregroundStyle(.secondary)
                Text(
                    "Quick recordings capture keys only while the red recording panel is visible. Escape cancels. Pausing or quitting clears recordings."
                )
                .font(.callout).foregroundStyle(.secondary)
            }.padding(.horizontal, 30).padding(.top, 46).padding(.bottom, 24)
        }
    }
    private func row<V: View>(_ title: String, _ hint: String, @ViewBuilder action: () -> V) -> some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fontWeight(.medium)
                Text(hint).foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            action()
        }
    }
}
