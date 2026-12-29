import AppKit
import SwiftUI

// Use the property wrapper also available in Command Line Tools without SwiftUIMacros.
typealias ViewState<Value> = SwiftUI.State<Value>

extension Color {
    static let iris = Color(red: 0.39, green: 0.32, blue: 0.88)
    static let surface = Color(nsColor: .textBackgroundColor)
    static let line = Color.primary.opacity(0.09)
    static let accentInk = Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0.72, green: 0.67, blue: 1, alpha: 1)
                : NSColor(srgbRed: 0.33, green: 0.25, blue: 0.81, alpha: 1)
        })
}

struct Mark: View {
    var body: some View {
        Image(systemName: "command").font(.system(size: 21, weight: .bold)).foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(
                LinearGradient(
                    colors: [.iris.opacity(0.82), .iris, .indigo],
                    startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 10)
            )
            .shadow(color: .iris.opacity(0.18), radius: 3, y: 2).accessibilityHidden(true)
    }
}

struct FilledStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white).padding(.horizontal, 14).frame(height: 34)
            .background(Color.iris.opacity(configuration.isPressed ? 0.73 : 1), in: RoundedRectangle(cornerRadius: 9))
            .shadow(color: .iris.opacity(0.14), radius: 2, y: 1).contentShape(Rectangle())
    }
}

private let modifiers = ["ctrl", "opt", "shift", "cmd"]
func orderedKeys(_ spec: String) -> [String] {
    let keys = spec.components(separatedBy: "+")
    return modifiers.filter(keys.contains) + keys.filter { !modifiers.contains($0) }
}
func shortcutLabel(_ spec: String) -> String { orderedKeys(spec).map(display).joined() }
func fullKeyName(_ key: String) -> String {
    ["ctrl": "Control", "opt": "Option", "shift": "Shift", "cmd": "Command"][key] ?? display(key)
}

struct Caps: View {
    let spec: String
    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(orderedKeys(spec).enumerated()), id: \.offset) { _, part in
                Group {
                    if part == "ctrl" { Image(systemName: "control") } else { Text(display(part)) }
                }.font(.system(size: 12, weight: .medium, design: .rounded))
                    .lineLimit(1).padding(.horizontal, part.count > 1 ? 7 : 5)
                    .frame(minWidth: 25, minHeight: 24)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.primary.opacity(0.16), lineWidth: 1))
                    .shadow(color: .black.opacity(0.1), radius: 0.2, y: 1)
            }
        }.accessibilityElement(children: .ignore).accessibilityLabel(
            orderedKeys(spec).map(fullKeyName).joined(separator: " plus "))
    }
}

@MainActor func appTitle(_ id: String) -> String {
    if id.isEmpty { return "All apps" }
    if let name = appNames[id] { return name }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
        let label =
            [
                "com.adobe.Photoshop": "Photoshop", "com.blackmagic-design.DaVinciResolve": "DaVinci Resolve",
                "com.adobe.PremierePro.25": "Premiere Pro", "com.microsoft.VSCode": "Visual Studio Code",
            ][id] ?? id
        appNames[id] = label
        unavailable.insert(id)
        return label
    }
    let name = (FileManager.default.displayName(atPath: url.path) as NSString).deletingPathExtension
    appNames[id] = name
    return name
}
@MainActor private var appNames: [String: String] = [:]
@MainActor private var unavailable = Set<String>()
@MainActor func refreshAppNames() {
    appNames.removeAll()
    unavailable.removeAll()
    icons.removeAll()
}

@MainActor extension Rule {
    func matches(_ term: String) -> Bool {
        if term.isEmpty { return true }
        let parts = orderedKeys(trigger)
        let keys = [
            name, group, leader, alternates.joined(separator: " "), leader + " " + trigger, trigger, target, detail,
            scope, display(target), hold, display(hold), shortcutLabel(trigger),
            parts.map(fullKeyName).joined(separator: " "),
        ]
        if keys.contains(where: { $0.localizedCaseInsensitiveContains(term) }) { return true }
        return actions.contains { action in
            (action.kind != "imageClick" && action.value.localizedCaseInsensitiveContains(term))
                || action.title.localizedCaseInsensitiveContains(term)
                || (action.kind == "app" && appTitle(action.value).localizedCaseInsensitiveContains(term))
        }
    }
    var missing: String? {
        for id in appIDs where !id.isEmpty {
            _ = appTitle(id)
            if unavailable.contains(id) { return id }
        }
        return nil
    }
    var detail: String {
        if remap { return device.isEmpty ? "All keyboards" : "Keyboard " + device }
        if let missing { return "Missing app · " + appTitle(missing) }
        return group.isEmpty ? appTitle(scope) : group
    }
    var symbol: String {
        if remap { return "arrow.left.arrow.right" }
        if actions.count > 1 { return "square.stack.3d.up" }
        return actions.first?.icon ?? "bolt"
    }
    var category: String { remap ? "Key remaps" : scope.isEmpty ? "Global" : appTitle(scope) }
    var groupTitle: String {
        if remap { return device.isEmpty ? "All keyboards" : (group.isEmpty ? device : group) }
        return group.isEmpty ? "Other shortcuts" : group
    }
}

extension Action {
    @MainActor var summary: String {
        switch kind {
        case "app": return appTitle(value)
        case "wait": return value + " ms"
        case "filter": return value == "ocr" ? "Read text from a copied image" : value
        case "key": return shortcutLabel(value)
        case "quick": return "Play with " + shortcutLabel(value)
        case "findMacro": return "Search enabled macros by name"
        case "webSearch": return "Ask for a search term"
        case "history": return "Choose a recent clip to paste"
        case "savedClips": return "Choose or save a named clip"
        case "switchApp": return "Choose a running application"
        case "switchWindow": return "Choose a window of the active app"
        case "clickAt": return "Position and clicks · " + value
        case "dragFrom": return "From " + value + " to the original cursor"
        case "imageClick": return "Offset · " + value.split(separator: ",").prefix(2).joined(separator: ", ")
        case "previous": return "Return to the last app"
        case "clipboard" where value == "%Parameter%": return "Ask for effect name"
        default: return value
        }
    }
}

enum RuleFilter: String, CaseIterable {
    case any = "All"
    case enabled = "Enabled"
    case disabled = "Disabled"
    case missing = "Missing app"
    @MainActor func includes(_ rule: Rule) -> Bool {
        switch self {
        case .any: return true
        case .enabled: return rule.enabled
        case .disabled: return !rule.enabled
        case .missing: return rule.missing != nil
        }
    }
}

struct RuleGroup: Identifiable {
    let id: String, title: String, category: String
    let members: [Rule]
    // Shortcuts come first, followed by menu-only and inactive groups.
    private var rank: Int {
        if members.contains(where: { $0.enabled && $0.kind == "macro" && $0.leader.isEmpty }) { return 0 }
        if members.contains(where: { $0.enabled && $0.kind != "command" }) { return 1 }
        return members.contains(where: { $0.enabled }) ? 2 : 3
    }
    @MainActor static func sections(_ rules: [Rule], filter: RuleFilter, query: String) -> [RuleGroup] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = rules.filter { filter.includes($0) && $0.matches(term) }
        let grouped = Dictionary(grouping: rows) { r in
            (r.remap ? "2" : r.scope.isEmpty ? "0" : "1" + r.scope) + "/" + r.groupTitle
        }
        return grouped.compactMap { key, items in
            guard let r = items.first else { return nil }
            return RuleGroup(id: key, title: r.groupTitle, category: r.category, members: items)
        }.sorted { a, b in
            if a.id.first != b.id.first { return a.id.first! < b.id.first! }
            if a.category != b.category { return a.category.localizedStandardCompare(b.category) == .orderedAscending }
            if a.rank != b.rank { return a.rank < b.rank }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }
}

@MainActor private var icons = [String: NSImage]()
struct AppIcon: View {
    let id: String
    var size: CGFloat = 18
    private var icon: NSImage? {
        if unavailable.contains(id) { return nil }
        if let cached = icons[id] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            unavailable.insert(id)
            return nil
        }
        let value = NSWorkspace.shared.icon(forFile: url.path)
        value.size = NSSize(width: 48, height: 48)
        icons[id] = value
        return value
    }
    var body: some View {
        if let icon {
            Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "app.dashed").font(.system(size: size * 0.78)).foregroundStyle(.secondary).frame(
                width: size, height: size)
        }
    }
}

struct Sidebar: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme
    private func item(_ section: SectionID, app: String = "", count: Int? = nil, group: SmartGroup? = nil) -> some View
    {
        let selected = section == model.section && (section != .app && section != .smart || model.appFilter == app)
        return Button {
            model.select(section, app: app)
        } label: {
            HStack(spacing: 9) {
                if app.isEmpty || group != nil {
                    Image(systemName: section.symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(
                        selected ? Color.accentInk : Color.secondary
                    ).frame(width: 18)
                } else {
                    AppIcon(id: app, size: 21)
                }
                Text(group?.name ?? (app.isEmpty ? section.rawValue : appTitle(app))).font(
                    .system(size: 13, weight: selected ? .semibold : .regular)
                ).lineLimit(1)
                Spacer(minLength: 3)
                if let count { Text("\(count)").monospacedDigit().font(.caption).foregroundStyle(.secondary) }
            }
            .foregroundStyle(selected ? Color.accentInk : Color.primary)
            .padding(.horizontal, 10).frame(height: 31).contentShape(Rectangle())
            .background(selected ? Color.iris.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func label(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 10)
            .padding(.vertical, 5)
    }
    var body: some View {
        let apps = Dictionary(grouping: model.rules.filter { !$0.scope.isEmpty && !$0.remap }, by: \.scope)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Mark()
                Text("Keyloom").font(.system(size: 19, weight: .bold, design: .rounded))
            }
            .padding(.leading, 9).padding(.top, 43).padding(.bottom, 18)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    label("Library")
                    ForEach([SectionID.all, .global, .macros, .remaps], id: \.self) { section in
                        item(section, count: model.matching(section).count)
                    }
                    item(.templates)
                    HStack {
                        label("Smart groups")
                        Spacer()
                        Button {
                            model.newGroup()
                        } label: {
                            Image(systemName: "plus").frame(width: 24, height: 23)
                        }
                        .buttonStyle(.plain).help("New smart group").accessibilityLabel("New smart group")
                    }.padding(.top, 10)
                    ForEach(model.groups) { group in
                        item(.smart, app: group.id, count: model.groupCounts[group.id] ?? 0, group: group)
                            .contextMenu { Button("Edit smart group…") { model.groupDraft = group } }
                    }
                    if !apps.isEmpty {
                        label("Applications").padding(.top, 12)
                        ForEach(
                            apps.keys.sorted {
                                appTitle($0).localizedStandardCompare(appTitle($1)) == .orderedAscending
                            }, id: \.self
                        ) { key in
                            item(.app, app: key, count: apps[key]?.count)
                        }
                    }
                }.padding(.bottom, 12)
            }.scrollIndicators(.automatic)
            Divider().padding(.bottom, 6)
            item(.diagnostics)
            item(.settings)
            Button {
                model.toggleRunning()
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(model.active ? .green : .orange).frame(width: 7, height: 7)
                    Text(model.status).font(.system(size: 12, weight: .medium))
                    Spacer()
                    Image(systemName: model.canPause ? "pause.fill" : "play.fill").font(.system(size: 10))
                        .foregroundStyle(Color.accentInk)
                    Text(model.canPause ? "Pause" : "Start").font(.system(size: 12, weight: .semibold)).foregroundStyle(
                        Color.accentInk)
                }.padding(11).background(Color.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.line))
            }.buttonStyle(.plain).padding(.top, 8).help(
                model.canPause ? "Pause and restore keys" : "Start enabled rules")
        }.padding(.horizontal, 12).padding(.bottom, 13).frame(width: 208)
            .background(scheme == .light ? Color(red: 0.955, green: 0.961, blue: 0.975) : Color(white: 0.125))
    }
}

struct TriggerLabel: View {
    let rule: Rule
    var body: some View {
        HStack(spacing: 5) {
            if !rule.leader.isEmpty {
                Caps(spec: rule.leader)
                Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.secondary)
            }
            if rule.trigger.isEmpty {
                Text(rule.leader.isEmpty ? "Menu" : "Click").font(.caption).foregroundStyle(.secondary)
            } else {
                Caps(spec: rule.trigger)
            }
            if rule.remap {
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                Caps(spec: rule.target)
                if !rule.hold.isEmpty { Image(systemName: "timer").help("Hold for " + display(rule.hold)) }
            }
        }.fixedSize()
    }
}

struct RuleMenu: View {
    let rule: Rule
    @ObservedObject var model: AppModel
    var body: some View {
        Button("Edit…") { model.edit(rule) }
        if !rule.remap && !rule.actions.contains(where: \.interactive) { Button("Debug steps…") { model.debug(rule) } }
        Button("Duplicate…") { model.copy(rule) }
        Button(rule.enabled ? "Disable" : "Enable") { model.toggle(rule) }
        Divider()
        Button("Delete…", role: .destructive) { model.pendingRemoval = rule }
    }
}

struct Inspector: View {
    let rule: Rule
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Rule details").font(.headline)
                Spacer()
                Menu {
                    RuleMenu(rule: rule, model: model)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Rule options")
            }.padding(.bottom, 18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(rule.name).font(.system(size: 19, weight: .semibold)).fixedSize(
                            horizontal: false, vertical: true)
                        Spacer(minLength: 2)
                        Toggle("Enabled", isOn: Binding(get: { rule.enabled }, set: { _ in model.toggle(rule) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    if let id = rule.missing {
                        Label(
                            "Choose an installed app for " + appTitle(id) + ".", systemImage: "exclamationmark.triangle"
                        ).foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true).help(id)
                        Button("Relink this app…") { model.relink(id) }.help(
                            "Pick a new app for every rule using this bundle ID")
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text(rule.remap ? "Device" : "Available in").font(.caption).foregroundStyle(.secondary)
                        HStack {
                            if !rule.scope.isEmpty {
                                AppIcon(id: rule.scope, size: 20)
                            } else {
                                Image(systemName: rule.remap ? "keyboard" : "globe").foregroundStyle(.secondary)
                            }
                            Text(rule.remap ? rule.detail : appTitle(rule.scope)).lineLimit(2)
                        }
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text(rule.remap ? "Remap" : "Trigger").font(.caption).foregroundStyle(.secondary)
                        TriggerLabel(rule: rule)
                        ForEach(rule.alternates, id: \.self) { spec in Caps(spec: spec) }
                    }
                    if !rule.hold.isEmpty {
                        Label("Hold \(rule.holdMS) ms · " + display(rule.hold), systemImage: "timer")
                        Text(appTitle(rule.scope)).font(.caption).foregroundStyle(.secondary)
                    }
                    if !rule.actions.isEmpty {
                        Divider()
                        HStack {
                            Text(rule.actions.count == 1 ? "Action" : "Actions in order").font(.headline)
                            Spacer()
                            if !rule.actions.contains(where: \.interactive) {
                                Button("Debug…") { model.debug(rule) }.buttonStyle(.link).disabled(model.runningMacro)
                            }
                        }
                        ForEach(Array(rule.actions.enumerated()), id: \.offset) { i, action in
                            HStack(alignment: .top, spacing: 10) {
                                ActionIcon(action: action, size: 26)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(action.title).fontWeight(.medium)
                                    if action.kind == "imageClick", let image = try? ReferenceImage(action.value) {
                                        Image(decorative: image.image, scale: 1).resizable().scaledToFit().frame(
                                            maxWidth: 154, maxHeight: 42)
                                    }
                                    Text(action.summary).font(.callout).foregroundStyle(.secondary).lineLimit(5)
                                        .textSelection(.enabled)
                                }
                            }.accessibilityElement(children: .combine)
                            if action.pointerAction {
                                Button("Test target", systemImage: "scope") { model.debug(rule, test: i) }.disabled(
                                    model.runningMacro
                                ).padding(.leading, 28)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 20)
            }.id(rule.id)
            Divider()
            Button {
                model.edit(rule)
            } label: {
                Label("Edit rule", systemImage: "pencil").frame(maxWidth: .infinity)
            }
            .buttonStyle(FilledStyle()).padding(.vertical, 14)
        }.padding(.horizontal, 19).padding(.top, 46).frame(width: 276)
            .background(Color.secondary.opacity(0.035))
    }
}

struct RuleLibrary: View {
    @ObservedObject var model: AppModel
    let compact: Bool
    @FocusState private var searchFocus: Bool
    @ViewState private var collapsed: Set<String> = []
    @ViewState private var filter = RuleFilter.any
    private struct Jump: Equatable {
        let id: String
        let nonce = UUID()
    }
    @ViewState private var jump: Jump?
    private var templates: Bool { model.section == .templates }
    private var title: String {
        model.selectedGroup?.name ?? (model.section == .app ? appTitle(model.appFilter) : model.section.rawValue)
    }
    private func toolbar(_ sections: [RuleGroup]) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                if model.section == .app { AppIcon(id: model.appFilter, size: 25) }
                Text(title).font(.system(size: 23, weight: .bold)).tracking(-0.45).lineLimit(1).help(title).lineLimit(1)
                Spacer()
                if sections.count > 1 && !templates {
                    Menu {
                        ForEach(sections) { group in
                            Button(
                                (model.section == .all || model.section == .macros ? group.category + "  ›  " : "")
                                    + group.title
                            ) {
                                collapsed.remove(group.id)
                                model.selectedID = group.members.first?.id
                                jump = Jump(id: "group:" + group.id)
                            }
                        }
                    } label: {
                        Label("Go to group", systemImage: "list.bullet.indent")
                    }
                    .menuStyle(.borderlessButton).fixedSize().help("Jump to a group")
                }
                Menu {
                    Button("New macro") { model.new(false) }
                    Button("New key remap") { model.new(true) }
                } label: {
                    Label("New rule", systemImage: "plus")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .foregroundStyle(Color.white).padding(.horizontal, 12).frame(height: 30)
                .background(Color.iris, in: RoundedRectangle(cornerRadius: 8)).tint(.white)
            }
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(templates ? "Search templates" : "Search names, keys or actions", text: $model.search)
                        .textFieldStyle(.plain).focused($searchFocus).onChange(of: model.focusSearch) { _, _ in
                            searchFocus = true
                        }
                    if model.search.isEmpty {
                        Text("⌘F").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button {
                            model.search = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).help("Clear search")
                    }
                }.padding(.horizontal, 10).frame(height: 32)
                    .background(Color.primary.opacity(0.044), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(searchFocus ? Color.iris : Color.line))
                if !templates {
                    Picker("Show rules", selection: $filter) {
                        ForEach(RuleFilter.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                    }.labelsHidden().frame(width: 113)
                    if model.selectedGroup == nil {
                        Button {
                            model.newGroup(filter: filter)
                        } label: {
                            Image(systemName: "folder.badge.plus")
                        }.controlSize(.large).help("Save search as smart group").accessibilityLabel(
                            "Save search as smart group")
                    }
                }
            }
            if let group = model.selectedGroup {
                HStack {
                    Text(group.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2).help(group.summary)
                    Spacer()
                    Button("Edit group…") { model.groupDraft = group }.buttonStyle(.link)
                }
            }
            if let message = model.attention {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(message).font(.callout).lineLimit(3).help(message)
                    Spacer()
                    Button("Settings") { model.select(.settings) }
                    if model.message != nil { Button("Dismiss") { model.message = nil } }
                }
            }
        }.padding(.horizontal, 20).padding(.top, 40).padding(.bottom, 14)
    }
    private func row(_ r: Rule) -> some View {
        HStack(spacing: 10) {
            if let action = r.actions.first(where: { $0.kind != "wait" }) ?? r.actions.first {
                ActionIcon(action: action, size: 23)
            } else {
                Image(systemName: r.symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(Color.accentInk)
                    .frame(width: 23)
            }
            Text(r.name).font(.system(size: 13, weight: .medium)).lineLimit(1).help(r.name)
            if r.missing != nil {
                Image(systemName: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).help(r.detail)
            }
            Spacer(minLength: 4)
            TriggerLabel(rule: r).foregroundStyle(Color.primary)
            Toggle("Enable " + r.name, isOn: Binding(get: { r.enabled }, set: { _ in model.toggle(r) }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden().padding(.leading, 5)
        }.frame(height: 37).opacity(r.enabled ? 1 : 0.68).contentShape(Rectangle())
            .accessibilityLabel(r.name)
    }
    private func header(_ group: RuleGroup) -> some View {
        Button {
            if collapsed.contains(group.id) { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: collapsed.contains(group.id) ? "chevron.right" : "chevron.down").font(
                    .system(size: 9, weight: .bold)
                ).frame(width: 11)
                if model.section == .all || model.section == .macros {
                    Text(group.category).foregroundStyle(Color.accentInk)
                    if group.title != group.category { Image(systemName: "chevron.right").font(.system(size: 8)) }
                }
                if group.title != group.category || (model.section != .all && model.section != .macros) {
                    Text(group.title).lineLimit(1)
                }
                Spacer()
                Text("\(group.members.count)").monospacedDigit()
            }.font(.system(size: 12, weight: .semibold)).frame(height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(.secondary)
    }
    private func grid(_ rules: [Rule]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 218), spacing: 14)], spacing: 14) {
                ForEach(rules) { r in
                    Button {
                        model.copy(r)
                    } label: {
                        VStack(alignment: .leading, spacing: 11) {
                            HStack {
                                if let action = r.actions.first {
                                    ActionIcon(action: action, size: 30)
                                } else {
                                    Image(systemName: r.symbol).foregroundStyle(Color.accentInk).font(.title2)
                                }
                                Spacer()
                                Label("Use", systemImage: "plus").foregroundStyle(Color.accentInk).font(.callout)
                            }
                            Text(r.name).font(.headline).lineLimit(1)
                            TriggerLabel(rule: r)
                            Text(r.remap ? "Key remap" : r.actions.map(\.title).joined(separator: " · ")).font(.caption)
                                .foregroundStyle(.secondary).lineLimit(1)
                        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            .background(Color.iris.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.line))
                    }.buttonStyle(.plain)
                }
            }.padding(20)
        }
    }

    var body: some View {
        let base = templates ? Rule.templates : model.matching(model.section)
        let sections = RuleGroup.sections(base, filter: templates ? .any : filter, query: model.search)
        let results = sections.flatMap(\.members)
        let selected = results.first(where: { $0.id == model.selectedID }) ?? results.first
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                toolbar(sections)
                Divider()
                if results.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").font(.largeTitle).foregroundStyle(.secondary)
                        Text(base.isEmpty ? "No rules here yet" : "No matches").font(.headline)
                        if !base.isEmpty {
                            Button("Clear search and filters") {
                                model.search = ""
                                filter = .any
                            }
                        } else {
                            Button("Create a rule") { model.new(model.section == .remaps) }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if templates {
                    grid(results)
                } else {
                    ScrollViewReader { proxy in
                        List(
                            selection: Binding<String?>(
                                get: { selected?.id }, set: { id in if let id { model.selectedID = id } })
                        ) {
                            ForEach(sections) { group in
                                header(group)
                                    .id("group:" + group.id)
                                    .selectionDisabled()
                                    .listRowBackground(Color.secondary.opacity(0.055))
                                    .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 11))
                                if !collapsed.contains(group.id) {
                                    ForEach(group.members) { r in
                                        row(r).tag(r.id).id(r.id)
                                            .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 11))
                                    }
                                }
                            }
                        }.listStyle(.plain).environment(\.defaultMinListRowHeight, 37)
                            .scrollContentBackground(.hidden).scrollIndicators(.visible)
                            .contextMenu(forSelectionType: String.self) { ids in
                                if let r = results.first(where: { ids.contains($0.id) }) {
                                    RuleMenu(rule: r, model: model)
                                }
                            } primaryAction: { ids in
                                if let r = results.first(where: { ids.contains($0.id) }) { model.edit(r) }
                            }
                            .onChange(of: jump) { _, event in if let event { proxy.scrollTo(event.id, anchor: .top) } }
                            .id(model.section.rawValue + model.appFilter + filter.rawValue)
                    }
                }
                Divider()
                HStack(spacing: 10) {
                    Text("\(results.count) " + (templates ? "templates" : "rules")).foregroundStyle(.secondary)
                    if !templates {
                        Text("·  \(results.filter(\.enabled).count) enabled").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if compact && !templates, let selected {
                        Button("Edit rule") { model.edit(selected) }
                    } else if !templates && sections.count > 1 {
                        Button(collapsed.isEmpty ? "Collapse groups" : "Expand groups") {
                            collapsed = collapsed.isEmpty ? Set(sections.map(\.id)) : []
                        }.buttonStyle(.link)
                    }
                }.font(.system(size: 12)).padding(.horizontal, 20).frame(height: 39)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let selected, !compact && !templates {
                Divider()
                Inspector(rule: selected, model: model)
            }
        }
        .onChange(of: model.section) { _, _ in
            filter = .any
            collapsed = []
        }
        .onChange(of: model.appFilter) { _, _ in
            filter = .any
            collapsed = []
        }
        .onChange(of: model.search) { _, _ in collapsed = [] }
        .onChange(of: filter) { _, _ in collapsed = [] }
    }
}

struct HomeView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model)
            Rectangle().fill(Color.line).frame(width: 1)
            Group {
                if model.section == .diagnostics {
                    DiagnosticsView(model: model)
                } else if model.section == .settings {
                    Preferences(model: model)
                } else {
                    GeometryReader { box in RuleLibrary(model: model, compact: box.size.width < 770) }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color.surface)
        }
        .frame(minWidth: 820, minHeight: 560).background(Color.surface).ignoresSafeArea().tint(.iris)
        .disabled(model.preview != nil)
        .overlay {
            if let rule = model.preview {
                ZStack {
                    Color.black.opacity(0.22)
                    VStack(spacing: 18) {
                        HStack {
                            Caps(spec: rule.trigger)
                            Image(systemName: "arrow.right")
                            Caps(spec: rule.target)
                        }
                        Text("Keep this remap?").font(.title2.bold())
                        Text("Try the key now. It will revert automatically after 15 seconds.").foregroundStyle(
                            .secondary)
                        HStack {
                            Button("Revert") { model.finishPreview(false) }.keyboardShortcut(.cancelAction).controlSize(
                                .large)
                            Button("Keep remap") { model.finishPreview(true) }.buttonStyle(FilledStyle())
                        }
                    }.padding(26).background(Color.surface, in: RoundedRectangle(cornerRadius: 16)).shadow(radius: 18)
                }.ignoresSafeArea()
            }
        }
        .sheet(item: $model.permissionGuide) { kind in AccessGuide(model: model, kind: kind) }
        .sheet(item: $model.groupDraft) { draft in GroupEditor(model: model, draft: draft) }
        .sheet(item: $model.draft) { draft in Editor(model: model, draft: draft) }
        .alert(
            "Delete this rule?",
            isPresented: Binding(
                get: { model.pendingRemoval != nil },
                set: { if !$0 { model.pendingRemoval = nil } }),
            presenting: model.pendingRemoval
        ) { rule in
            Button("Delete", role: .destructive) { model.remove(rule) }
            Button("Cancel", role: .cancel) {}
        } message: { rule in
            Text("“\(rule.name)” will be removed from this Mac.")
        }
    }
}
