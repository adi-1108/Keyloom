import SwiftUI

struct SmartGroup: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var name = ""
    var query = ""
    var kind = "all"
    var enabled: Bool?
    var missing = false
    var action = ""
    var apps = Set<String>()

    @MainActor func matches(_ rule: Rule) -> Bool {
        if let enabled, enabled != rule.enabled { return false }
        if kind == "global" && (rule.remap || !rule.scope.isEmpty) { return false }
        if kind == "macros" && rule.remap || kind == "remaps" && !rule.remap { return false }
        if !apps.isEmpty && !apps.contains(rule.scope) { return false }
        if !action.isEmpty && !rule.actions.contains(where: { $0.kind == action }) { return false }
        return (!missing || rule.missing != nil) && rule.matches(query)
    }
    @MainActor var summary: String {
        var parts: [String] = []
        if let enabled { parts.append(enabled ? "Enabled" : "Disabled") }
        if missing { parts.append("Missing app") }
        if kind != "all" { parts.append(kind.capitalized) }
        if !action.isEmpty { parts.append(Action.make(action).title) }
        if !apps.isEmpty { parts.append(apps.map { appTitle($0) }.sorted().joined(separator: " or ")) }
        if !query.isEmpty { parts.append("“" + query + "”") }
        return parts.isEmpty ? "All rules" : parts.joined(separator: " · ")
    }

    static func load(store: Store) throws -> [SmartGroup] {
        let url = store.directory.appendingPathComponent("smart-groups.json")
        guard FileManager.default.fileExists(atPath: url.path) else {
            return [SmartGroup(id: "missing", name: "Apps to fix", enabled: true, missing: true)]
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let list = try JSONDecoder().decode([SmartGroup].self, from: Store.read(file))
        guard list.count <= 64, Set(list.map(\.id)).count == list.count else { throw Problem("Invalid smart groups.") }
        return list
    }
    static func save(_ groups: [SmartGroup], store: Store) throws {
        guard groups.count <= 64 else { throw Problem("Keyloom supports up to 64 smart groups.") }
        let data = try Store.encode(groups)
        guard data.count <= Engine.limit else { throw Problem("Reduce the number of filters.") }
        try store.prepare()
        let path = store.directory.appendingPathComponent("smart-groups.json")
        try data.write(to: path, options: .atomic)
        guard chmod(path.path, 0o600) == 0 else { throw Problem("Could not protect saved views.") }
    }
}

@MainActor extension AppModel {
    var selectedGroup: SmartGroup? { section == .smart ? groups.first { $0.id == appFilter } : nil }
    func newGroup(filter: RuleFilter = .any) {
        var draft = SmartGroup(query: search.trimmingCharacters(in: .whitespacesAndNewlines))
        switch section {
        case .global: draft.kind = "global"
        case .macros: draft.kind = "macros"
        case .remaps: draft.kind = "remaps"
        case .app:
            draft.apps.insert(appFilter)
            draft.kind = "macros"
        default: break
        }
        draft.enabled = filter == .enabled ? true : filter == .disabled ? false : nil
        draft.missing = filter == .missing
        groupDraft = draft
    }
    func updateGroups(_ list: [SmartGroup]) throws {
        guard !isolated, !groupsUnavailable else {
            throw Problem("Could not read saved groups. Your previous file was preserved.")
        }
        try SmartGroup.save(list, store: store)
        groups = list
    }
}

struct GroupEditor: View {
    @ObservedObject var model: AppModel
    @ViewState var draft: SmartGroup
    @ViewState private var error = ""
    @ViewState private var confirm = false
    private var editing: Bool { model.groups.contains { $0.id == draft.id } }
    private var apps: [String] {
        Set(model.rules.map(\.scope)).union(draft.apps).filter { !$0.isEmpty }.sorted { appTitle($0) < appTitle($1) }
    }
    private var actions: [String] {
        Set(model.rules.flatMap { $0.actions.map(\.kind) }).sorted { Action.make($0).title < Action.make($1).title }
    }
    private func save(removing: Bool = false) {
        do {
            var list = model.groups
            if removing {
                list.removeAll { $0.id == draft.id }
            } else {
                draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                draft.query = draft.query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (1...50).contains(draft.name.count), draft.query.count <= 200 else {
                    throw Problem("Choose a name up to 50 characters and search text up to 200.")
                }
                guard
                    !list.contains(where: {
                        $0.id != draft.id && $0.name.localizedCaseInsensitiveCompare(draft.name) == .orderedSame
                    })
                else { throw Problem("Choose a different group name.") }
                if let index = list.firstIndex(where: { $0.id == draft.id }) {
                    list[index] = draft
                } else {
                    list.append(draft)
                }
            }
            try model.updateGroups(list)
            model.groupDraft = nil
            if removing { model.select(.all) } else { model.select(.smart, app: draft.id) }
        } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(editing ? "Edit smart group" : "New smart group").font(.title2.bold())
            TextField("Group name", text: $draft.name).textFieldStyle(.roundedBorder).controlSize(.large)
            Text("Show rules that match all of these filters.").foregroundStyle(.secondary)
            TextField("Search names, keys or actions", text: $draft.query).textFieldStyle(.roundedBorder)
            HStack {
                Picker("Rules", selection: $draft.kind) {
                    Text("All rules").tag("all")
                    Text("Global").tag("global")
                    Text("Macros").tag("macros")
                    Text("Remaps").tag("remaps")
                }
                Picker("State", selection: $draft.enabled) {
                    Text("Any").tag(Bool?.none)
                    Text("Enabled").tag(Bool?.some(true))
                    Text("Disabled").tag(Bool?.some(false))
                }
            }
            Picker("Contains", selection: $draft.action) {
                Text("Any action").tag("")
                ForEach(actions, id: \.self) { op in Text(Action.make(op).title).tag(op) }
            }
            Menu {
                Button("Any app") { draft.apps.removeAll() }
                ForEach(apps, id: \.self) { id in
                    Toggle(
                        appTitle(id),
                        isOn: Binding(
                            get: { draft.apps.contains(id) },
                            set: { selected in
                                if selected { draft.apps.insert(id) } else { draft.apps.remove(id) }
                            }))
                }
            } label: {
                Text(draft.apps.isEmpty ? "Any app" : draft.apps.map { appTitle($0) }.sorted().joined(separator: ", "))
                    .lineLimit(1)
            }
            Toggle("Only rules with missing apps", isOn: $draft.missing)
            Text("\(model.rules.filter(draft.matches).count) matching rules").font(.headline).foregroundStyle(
                Color.accentInk)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            Divider()
            HStack {
                if editing { Button("Remove group…", role: .destructive) { confirm = true } }
                Spacer()
                Button("Cancel") { model.groupDraft = nil }.keyboardShortcut(.cancelAction)
                Button("Save group") { save() }.buttonStyle(FilledStyle()).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 460).background(Color.surface).tint(.iris)
            .alert("Remove this smart group?", isPresented: $confirm) {
                Button("Remove", role: .destructive) { save(removing: true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("All of your rules stay in the library.")
            }
    }
}
