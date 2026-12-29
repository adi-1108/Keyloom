import AppKit
import SwiftUI

/// The Blood compiler groups entries and chooses the representative action.
/// The layout call uses a fixed six-word buffer and never parses the library.
struct PaletteLayout: Equatable {
    let columns, rows: Int
    let width, height, contentHeight, tileHeight: CGFloat
    var size: NSSize { NSSize(width: width, height: height) }
    var scrolls: Bool { contentHeight > height - 84 }
    init?(_ items: [PaletteItem], available: CGSize) {
        guard let first = items.first, available.width.isFinite, available.height.isFinite,
            available.width >= 236, available.height >= 150
        else { return nil }
        var out = [UInt64](repeating: 0, count: 6)
        guard
            kl_panel_layout(
                UInt64(items.count), UInt64(clamping: first.rule.columns),
                UInt64(min(available.width, 16384)), UInt64(min(available.height, 16384)), &out, 6) == 1
        else { return nil }
        columns = Int(out[0])
        rows = Int(out[1])
        width = CGFloat(out[2])
        height = CGFloat(out[3])
        contentHeight = CGFloat(out[4])
        tileHeight = CGFloat(out[5])
    }

    func origin(at cursor: CGPoint, inside bounds: CGRect) -> CGPoint {
        let below = cursor.y - height - 10
        let proposed = below < bounds.minY && cursor.y + height + 10 <= bounds.maxY ? cursor.y + 10 : below
        return CGPoint(
            x: min(max(cursor.x - width / 2, bounds.minX), bounds.maxX - width).rounded(),
            y: min(max(proposed, bounds.minY), bounds.maxY - height).rounded())
    }
}

struct KeyTag: View {
    let spec: String
    var highlighted = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let dark = scheme == .dark
        Text(shortcutLabel(spec))
            .font(.system(size: 13, weight: .semibold, design: .rounded)).lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(highlighted ? Color.accentInk : Color.primary.opacity(0.85))
            .padding(.horizontal, 8).frame(minWidth: 28, minHeight: 27)
            .background(
                highlighted ? Color.iris.opacity(dark ? 0.26 : 0.10) : Color.primary.opacity(dark ? 0.10 : 0.045),
                in: shape
            )
            .overlay(shape.strokeBorder(highlighted ? Color.accentInk.opacity(0.32) : Color.primary.opacity(0.12)))
            .accessibilityLabel(orderedKeys(spec).map(fullKeyName).joined(separator: " plus "))
    }
}

struct ActionIcon: View {
    let action: Action
    var size: CGFloat = 34
    var symbol: (String, Color) {
        switch action.kind {
        case "chrome", "url":
            // Never fetch a favicon or show a URL query in the palette.
            let host = URLComponents(string: action.value)?.host?.lowercased() ?? ""
            switch host {
            case "mail.google.com", "outlook.live.com": return ("envelope.fill", .blue)
            case "calendar.google.com": return ("calendar", .red)
            case "youtube.com", "www.youtube.com", "youtu.be": return ("play.rectangle.fill", .red)
            case "magnific.com", "www.magnific.com", "www.freepik.com": return ("wand.and.stars", .orange)
            case "flow.google.com", "labs.google": return ("film.stack", .blue)
            case "frame.io", "next.frame.io", "app.frame.io", "vimeo.com": return ("play.square.stack.fill", .purple)
            case "drive.google.com": return ("folder.fill", .blue)
            case "docs.google.com": return ("doc.text.fill", .blue)
            case "github.com", "gitlab.com": return ("chevron.left.forwardslash.chevron.right", .accentInk)
            default: return ("globe", .blue)
            }
        case "history", "savedClips", "clipboard", "filter": return (action.icon, .teal)
        case "key":
            switch action.value {
            case "cmd+c": return ("doc.on.doc", .blue)
            case "cmd+v": return ("clipboard", .teal)
            case "cmd+x": return ("scissors", .orange)
            case "cmd+z": return ("arrow.uturn.backward", .indigo)
            case "cmd+s": return ("square.and.arrow.down", .blue)
            case "cmd+f": return ("magnifyingglass", .blue)
            case "cmd+d": return ("plus.square.on.square", .purple)
            default: return (action.icon, .accentInk)
            }
        case "text": return ("textformat", .purple)
        case "clickAt", "imageClick", "dragFrom": return (action.icon, .orange)
        case "quick": return ("record.circle", .red)
        case "webSearch", "findMacro": return (action.icon, .blue)
        default: return (action.icon, .accentInk)
        }
    }
    var body: some View {
        if action.kind == "app" {
            AppIcon(id: action.value, size: size)
        } else {
            let (name, tint) = symbol
            Image(systemName: name).font(.system(size: size * 0.49, weight: .medium))
                .foregroundStyle(tint).frame(width: size, height: size)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}

private struct PaletteTile: View {
    let item: PaletteItem
    let height: CGFloat
    let choose: (Rule?) -> Void
    @ViewState private var hovering = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let r = item.rule
        Button {
            choose(r)
        } label: {
            HStack(spacing: 10) {
                ActionIcon(action: item.feature, size: height > 54 ? 36 : 32)
                Text(r.name).font(.system(size: 14, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                    .truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                if !item.shortcut.isEmpty {
                    KeyTag(spec: item.shortcut, highlighted: hovering).layoutPriority(1)
                } else {
                    Image(systemName: "cursorarrow.click").foregroundStyle(.secondary).frame(width: 26).help(
                        "Click to run")
                }
            }.padding(.horizontal, 12).frame(maxWidth: .infinity).frame(height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(TileStyle(hovering: hovering, dark: scheme == .dark))
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
        .accessibilityLabel(r.name)
        .accessibilityHint(
            item.shortcut.isEmpty
                ? "Click to run" : "Press " + orderedKeys(item.shortcut).map(fullKeyName).joined(separator: " plus ")
        )
        .help(
            ([r.name] + ([r.trigger] + r.alternates).filter { !$0.isEmpty }.map(shortcutLabel)).joined(
                separator: "  ·  "))
    }
    private struct TileStyle: ButtonStyle {
        let hovering: Bool
        let dark: Bool
        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            let background: Color = dark ? .white.opacity(0.066) : .white.opacity(0.95)
            configuration.label
                .background(background, in: shape)
                .overlay(
                    shape.fill(Color.iris.opacity(configuration.isPressed ? 0.19 : hovering ? 0.09 : 0))
                        .allowsHitTesting(false)
                )
                .overlay(
                    shape.strokeBorder(
                        hovering ? Color.accentInk.opacity(0.72) : Color.primary.opacity(dark ? 0.085 : 0.075)))
        }
    }
}

struct PaletteGrid: View {
    let members: [PaletteItem]
    let layout: PaletteLayout
    let choose: (Rule?) -> Void
    @Environment(\.colorScheme) private var scheme

    private var grid: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8), count: layout.columns), spacing: 8
        ) {
            ForEach(members) { item in PaletteTile(item: item, height: layout.tileHeight, choose: choose) }
        }
    }
    var body: some View {
        let first = members.first?.rule
        let group = first?.group.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let scope = first?.scope ?? ""
        let title = group.isEmpty ? "Shortcuts" : group
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                if scope.isEmpty { Mark() } else { AppIcon(id: scope, size: 36) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 17, weight: .semibold)).lineLimit(1).help(title)
                    Text(
                        appTitle(scope) + "  ·  " + String(members.count)
                            + (members.count == 1 ? " shortcut" : " shortcuts")
                    )
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if let first, layout.width > 315 { KeyTag(spec: first.leader, highlighted: true).lineLimit(1) }
                Button {
                    choose(nil)
                } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 26, height: 26).background(.primary.opacity(0.07), in: Circle()).contentShape(
                            Circle())
                }.buttonStyle(.plain).help("Close (Esc)").accessibilityLabel("Close shortcuts")
            }.padding(.horizontal, 4).frame(height: 70)
            if layout.scrolls {
                ScrollView { grid }.frame(height: layout.height - 84)
            } else {
                grid.frame(height: layout.contentHeight)
            }
        }.padding(.horizontal, 14).padding(.bottom, 14).frame(width: layout.width, height: layout.height)
            .background(dark ? Color(white: 0.128) : Color(white: 0.957))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(dark ? 0.16 : 0.12)))
    }
}

@MainActor final class Palette {
    private var panel: NSPanel?
    private var timeout: DispatchWorkItem?
    private var eviction: DispatchWorkItem?
    private var choose: ((Rule?) -> Void)?
    private var presented: Presentation?
    var conserveMemory = false {
        didSet {
            if conserveMemory && choose == nil && panel?.isVisible == false { releasePanel() }
        }
    }
    private struct Presentation: Equatable {
        let first: String, revision: String
        let layout: PaletteLayout
    }

    func hide() {
        timeout?.cancel()
        timeout = nil
        choose = nil
        guard panel?.isVisible == true else { return }
        panel?.orderOut(nil)
        if conserveMemory {
            releasePanel()
            return
        }
        let release = DispatchWorkItem { [weak self] in
            guard let self, self.panel?.isVisible == false else { return }
            self.releasePanel()
        }
        eviction = release
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: release)
    }
    func reset() {
        hide()
        releasePanel()
    }
    private func releasePanel() {
        eviction?.cancel()
        eviction = nil
        panel?.contentView = nil
        panel = nil
        presented = nil
    }
    private func pick(_ rule: Rule?) {
        let handler = choose
        hide()
        handler?(rule)
    }

    func show(_ members: [PaletteItem], revision: String, choose: @escaping (Rule?) -> Void) {
        hide()
        eviction?.cancel()
        eviction = nil
        var mouse = NSEvent.mouseLocation
        var visible = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame
        #if CAPTURE
            if let testBounds {
                visible = testBounds
                mouse = CGPoint(x: testBounds.midX, y: testBounds.midY)
            }
        #endif
        guard let first = members.first, let frame = visible?.insetBy(dx: 10, dy: 10),
            let layout = PaletteLayout(members, available: frame.size)
        else {
            choose(nil)
            return
        }
        let window: NSPanel
        if let panel {
            window = panel
        } else {
            window = NSPanel(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel = window
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = true
            window.hidesOnDeactivate = false
            window.isFloatingPanel = true
            window.level = .popUpMenu
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.animationBehavior = .none
            window.isReleasedWhenClosed = false
        }
        let request = Presentation(first: first.id, revision: revision, layout: layout)
        // Only the last, unscrolled view is reusable. Callbacks always target the current front app.
        if request != presented || layout.scrolls {
            let host = NSHostingView(
                rootView: PaletteGrid(members: members, layout: layout) { [weak self] rule in self?.pick(rule) })
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: layout.size)
            window.contentView = host
            window.setContentSize(layout.size)
            presented = request
        }
        self.choose = choose
        window.setFrameOrigin(layout.origin(at: mouse, inside: frame))
        window.orderFrontRegardless()
        let work = DispatchWorkItem { [weak self] in self?.pick(nil) }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
    }
    #if CAPTURE
        var hasPanel: Bool { panel != nil }
        var testBounds: CGRect?
        func drawForMeasurement() -> Bool {
            guard let panel, panel.isVisible, let content = panel.contentView else { return false }
            content.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            return content.bounds.size == presented?.layout.size
        }
        func chooseForTesting(_ rule: Rule?) { pick(rule) }
    #endif
}
