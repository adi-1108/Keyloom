import AppKit
import IOKit.hid
import SwiftUI

struct AccessState: Equatable {
    let accessibility: Bool
    let input: String
    let screen: Bool
    let posting: Bool

    static func current() -> Self {
        let status = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        let input =
            status == kIOHIDAccessTypeGranted ? "granted" : status == kIOHIDAccessTypeDenied ? "denied" : "unknown"
        return Self(
            accessibility: AXIsProcessTrusted(), input: input, screen: CGPreflightScreenCaptureAccess(),
            posting: CGPreflightPostEventAccess())
    }
    func label(_ kind: AccessKind) -> String {
        switch kind {
        case .accessibility:
            if accessibility && !posting { return "Cannot send keys" }
            return accessibility ? "Allowed" : "Needs access"
        case .input: return input == "granted" ? "Allowed" : input == "denied" ? "Needs access" : "Not requested"
        case .screen: return screen ? "Allowed" : "Not granted"
        }
    }
    func allows(_ kind: AccessKind) -> Bool {
        switch kind {
        case .accessibility: return accessibility && posting
        case .input: return input == "granted"
        case .screen: return screen
        }
    }
}

enum AccessKind: String, CaseIterable, Identifiable {
    case accessibility = "Accessibility"
    case input = "Input Monitoring"
    case screen = "Screen Recording"
    var id: String { rawValue }
    var purpose: String {
        switch self {
        case .accessibility: return "Listen for shortcuts, send keystrokes and verify click targets."
        case .input: return "Read the dedicated keypad on a USB mouse for its button remaps."
        case .screen: return "Find a control by image in the target app. Optional for other rules."
        }
    }
    var symbol: String {
        switch self {
        case .accessibility: return "accessibility"
        case .input: return "keyboard"
        case .screen: return "viewfinder"
        }
    }
    var url: URL? {
        let pane = self == .accessibility ? "Accessibility" : self == .input ? "ListenEvent" : "ScreenCapture"
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane)
    }
    @MainActor func requestIfNeeded(_ state: AccessState) {
        if state.allows(self) { return }
        switch self {
        case .accessibility:
            if !state.accessibility {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            } else {
                _ = CGRequestPostEventAccess()
            }
        case .input: _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        case .screen: _ = CGRequestScreenCaptureAccess()
        }
    }
}

struct AccessRows: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Mac permissions").font(.headline)
                Spacer()
                Button("Check again", systemImage: "arrow.clockwise") { model.checkPermissions() }.buttonStyle(.link)
            }
            ForEach(AccessKind.allCases) { kind in
                let granted = model.access.allows(kind)
                HStack(spacing: 12) {
                    Image(systemName: kind.symbol).frame(width: 22).foregroundStyle(Color.accentInk)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(kind.rawValue).fontWeight(.medium)
                        Text(kind.purpose).font(.callout).foregroundStyle(.secondary).fixedSize(
                            horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button {
                        model.permissionGuide = kind
                    } label: {
                        Label(
                            model.access.label(kind),
                            systemImage: granted ? "checkmark.circle.fill" : "arrow.up.right.circle"
                        )
                        .foregroundStyle(granted ? Color.green : Color.accentInk)
                    }.buttonStyle(.plain).help("Set up " + kind.rawValue)
                        .accessibilityLabel(kind.rawValue + ", " + model.access.label(kind))
                }.padding(.vertical, 6)
            }
        }
    }
}

struct AccessGuide: View {
    @ObservedObject var model: AppModel
    let kind: AccessKind
    private var app: URL { Bundle.main.bundleURL }
    private func instruction(_ number: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(number).font(.callout.weight(.bold)).foregroundStyle(Color.accentInk)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
    var body: some View {
        let ready = model.access.allows(kind)
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: kind.symbol).font(.title2).foregroundStyle(Color.accentInk)
                Text(kind.rawValue).font(.title2.bold())
                Spacer()
                Text(model.access.label(kind)).font(.callout.bold()).foregroundStyle(ready ? Color.green : Color.orange)
            }
            Text(kind.purpose).foregroundStyle(.secondary)
            if !ready {
                instruction(
                    "1",
                    "Open Privacy & Security, then turn on Keyloom in "
                        + (kind == .screen ? "Screen & System Audio Recording." : kind.rawValue + "."))
                instruction("2", "If Keyloom is missing, drag this app into the list or use the + button to select it.")
            }
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 43, height: 43)
                VStack(alignment: .leading, spacing: 4) {
                    Text(ready ? "This copy has access" : "Drag Keyloom to System Settings").fontWeight(.medium)
                    Text(app.path).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).help(
                        app.path)
                }
                Spacer()
                Image(systemName: "hand.draw").foregroundStyle(.secondary)
            }.padding(12).background(Color.iris.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10).stroke(
                        Color.accentInk.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                )
                .contentShape(Rectangle()).onDrag { NSItemProvider(object: app as NSURL) }
            if !ready {
                instruction(
                    "3",
                    "If the switch is already on, remove only the old Keyloom entry with −, add this copy and enable it. Reopen Keyloom if macOS asks."
                )
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([app]) }
                Button("Check again") { model.checkPermissions() }
                Spacer()
                Button("Quit & Reopen") { model.reopen() }.disabled(
                    model.isolated || model.canPause || model.liveCheck.running || model.runningMacro
                        || model.preview != nil)
            }
            if model.canPause { Text("Pause Keyloom before reopening.").font(.caption) }
            Divider()
            HStack {
                Button(ready ? "Done" : "Close") { model.permissionGuide = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Open System Settings", systemImage: "arrow.up.right") { model.openPermission(kind) }
                    .buttonStyle(FilledStyle())
            }
        }.padding(24).frame(width: 510).background(Color.surface).tint(.iris)
            .onAppear { model.watchAccess() }
    }
}
