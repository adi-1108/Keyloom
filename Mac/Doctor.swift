import AppKit
import SwiftUI

/// A read-only report. Never claims a device and never returns rule text or action arguments.
struct Doctor: Encodable {
    struct Device: Encodable, Identifiable {
        let id, name, state: String
        let connected: Bool
        let ruleCount: Int
        let requiresKeypad: Bool
    }
    let appRunning: Bool
    let revision: String
    let loadedRevision: String?
    let permissions: [String: String]
    let requiredPermissions: [String]
    let missingApps: [String]
    let missingRules: Int
    let enabledMissingRules: Int
    let devices: [Device]
    let conflicts: [String]
    let blockers: [String]
    var ready: Bool
    init(
        snapshot: Snapshot, live: LiveStatus?, keyboards: [Keyboard],
        lookup: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
        running: (String) -> Bool = { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    ) {
        revision = snapshot.revision
        loadedRevision = live?.revision
        appRunning = live != nil
        func label(_ bit: Bool?) -> String { bit.map { $0 ? "granted" : "denied" } ?? "unknown" }
        let granted = [
            "accessibility": label(live?.accessibility), "inputMonitoring": live?.inputMonitoring ?? "unknown",
            "screenRecording": label(live?.screenRecording), "eventPosting": label(live?.posting),
        ]
        permissions = granted
        let rules = snapshot.library.rules
        let active = rules.filter(\.enabled)
        let remaps = active.filter(\.remap)
        let macros = active.contains { !$0.remap }
        let pads = Set(remaps.filter { $0.target.hasPrefix("button") || !$0.hold.isEmpty }.map(\.device))
        var needed = [String]()
        if macros || !pads.isEmpty { needed += ["accessibility", "eventPosting"] }
        if !remaps.isEmpty { needed.append("inputMonitoring") }
        if active.contains(where: { $0.actions.contains { $0.kind == "imageClick" } }) {
            needed.append("screenRecording")
        }
        requiredPermissions = needed
        var known = [String: Bool]()
        var affected = 0
        var enabled = 0
        for rule in rules {
            var missing = false
            for id in rule.appIDs where !id.isEmpty {
                if known[id] == nil { known[id] = lookup(id) }
                if known[id] != true { missing = true }
            }
            if missing {
                affected += 1
                if rule.enabled { enabled += 1 }
            }
        }
        missingRules = affected
        enabledMissingRules = enabled
        missingApps = known.filter { !$0.value }.keys.sorted()
        let busy = !pads.isEmpty && running("org.pqrs.Karabiner-Core-Service")
        var conflicts = [String]()
        if busy { conflicts.append("Karabiner-Elements") }
        if active.contains(where: { $0.id.hasPrefix("km-") }) && running("com.stairways.keyboardmaestro.engine") {
            conflicts.append("Keyboard Maestro Engine")
        }
        self.conflicts = conflicts
        var all = keyboards
        for id in Set(remaps.map(\.device)).sorted() where !id.isEmpty && !keyboards.contains(where: { $0.id == id }) {
            all.append(Keyboard(id: id, name: "Saved device"))
        }
        let matched = live?.revision == snapshot.revision
        let rows = all.map { keyboard -> Device in
            let connected = keyboards.contains { $0.id == keyboard.id }
            let count = remaps.filter { $0.device == keyboard.id || $0.device.isEmpty }.count
            let pad = pads.contains(keyboard.id)
            let state: String
            if !connected {
                state = "Disconnected"
            } else if count == 0 {
                state = "Ready"
            } else if pad && busy {
                state = "Busy"
            } else if granted["inputMonitoring"] == "denied"
                || (pad && (live?.accessibility == false || live?.posting == false))
            {
                state = "Permission needed"
            } else if matched && live?.mappedDeviceIDs?.contains(keyboard.id) == true {
                state = "Ready"
            } else {
                state = "Unknown"
            }
            return Device(
                id: keyboard.id, name: keyboard.name, state: state, connected: connected, ruleCount: count,
                requiresKeypad: pad)
        }
        devices = rows
        var issues = [String]()
        if live == nil {
            issues.append("Open Keyloom to check its permissions.")
        } else if !matched {
            issues.append("Reload the saved library in Keyloom.")
        }
        if !conflicts.isEmpty { issues.append("Quit " + conflicts.joined(separator: " and ") + " before switching.") }
        if needed.contains(where: { granted[$0] != "granted" }) { issues.append("Check required access in Settings.") }
        if enabled > 0 { issues.append("\(enabled) enabled rules need an app.") }
        if rows.contains(where: { $0.ruleCount > 0 && $0.state != "Ready" }) || (!remaps.isEmpty && keyboards.isEmpty) {
            issues.append("Verify the devices with assigned remaps.")
        }
        if macros && live?.macrosActive != true { issues.append("Shortcut listener is off.") }
        if live?.lastError != nil { issues.append("Review the message in Keyloom.") }
        if active.isEmpty { issues.append("No enabled rules.") }
        blockers = issues
        ready = issues.isEmpty
    }
}

extension Rule {
    var appIDs: [String] {
        [scope] + actions.compactMap { $0.kind == "app" ? $0.value : ($0.kind == "chrome" ? "com.google.Chrome" : nil) }
    }
}

struct DiagnosticsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                HStack {
                    Text("Diagnostics").font(.system(size: 23, weight: .bold))
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") { model.refreshDiagnosis() }
                }
                if let report = model.diagnosis {
                    VStack(alignment: .leading, spacing: 9) {
                        Label(
                            report.ready ? "Engine ready" : "Before you switch",
                            systemImage: report.ready ? "checkmark.circle.fill" : "list.bullet.clipboard"
                        ).font(.headline)
                        ForEach(report.blockers, id: \.self) { Text($0).font(.callout) }
                        Text("Loaded revision " + (report.loadedRevision.map { String($0.prefix(12)) } ?? "unknown"))
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(15)
                        .background(Color.iris.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                    LiveTestView(model: model)
                    Divider()
                    AccessRows(model: model)
                    Divider()
                    Text("Keyboards and mouse keypads").font(.headline)
                    ForEach(report.devices) { device in
                        HStack {
                            Image(systemName: device.requiresKeypad ? "computermouse" : "keyboard").frame(width: 21)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(device.name).fontWeight(.medium)
                                Text(
                                    device.id + "  ·  "
                                        + (device.ruleCount == 0 ? "No remaps" : "\(device.ruleCount) remaps")
                                ).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(device.state).foregroundStyle(device.state == "Ready" ? Color.green : Color.orange)
                        }
                    }
                    Text("Unknown means Keyloom has not verified access. Refresh never takes over a device.").font(
                        .callout
                    ).foregroundStyle(.secondary)
                    if !report.missingApps.isEmpty {
                        Divider()
                        Text("Missing apps · \(report.missingRules) rules").font(.headline)
                        ForEach(report.missingApps, id: \.self) { id in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(appTitle(id))
                                    Text(id).foregroundStyle(.secondary).font(.caption).textSelection(.enabled)
                                }
                                Spacer()
                                Button("Relink…") { model.relink(id) }.disabled(model.canPause)
                            }
                        }
                    }
                } else {
                    Text(model.attention ?? "Open the rule library to continue.")
                }
            }.frame(maxWidth: 720, alignment: .leading).padding(.horizontal, 30).padding(.top, 44).padding(.bottom, 30)
        }.onAppear { model.refreshDiagnosis() }
    }
}
