import AppKit
import SwiftUI

struct PaletteGrid: View {
    let members: [Rule]
    let choose: (Rule?) -> Void
    var body: some View {
        let columns = min(4, members.first?.columns ?? 2)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Caps(spec: members.first?.leader ?? "")
                Text(members.first?.group ?? "Shortcuts").font(.headline)
                Spacer()
                Button {
                    choose(nil)
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).help("Close (Esc)").accessibilityLabel("Close shortcuts")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
                ForEach(members) { rule in
                    Button {
                        choose(rule)
                    } label: {
                        HStack(spacing: 7) {
                            if !rule.trigger.isEmpty { Caps(spec: rule.trigger) }
                            Text(rule.name).lineLimit(1)
                            Spacer(minLength: 0)
                        }.padding(.horizontal, 9).frame(height: 40).frame(maxWidth: .infinity)
                            .background(Color.surface.opacity(0.82), in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).help(rule.name)
                }
            }
        }.padding(14).frame(width: CGFloat(columns) * 205 + 28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.line))
    }
}

@MainActor
final class Palette {
    private var panel: NSPanel?
    private var timeout: DispatchWorkItem?

    func hide() {
        timeout?.cancel()
        timeout = nil
        panel?.orderOut(nil)
    }
    func show(_ members: [Rule], choose: @escaping (Rule?) -> Void) {
        hide()
        let mouse = NSEvent.mouseLocation
        guard let frame = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame else {
            choose(nil)
            return
        }
        let window =
            panel
            ?? NSPanel(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel = window
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.isFloatingPanel = true
        window.level = .popUpMenu
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let view = NSHostingView(rootView: PaletteGrid(members: members, choose: choose))
        window.contentView = view
        let size = view.fittingSize
        window.setContentSize(size)
        let x = max(frame.minX, min(mouse.x - size.width / 2, frame.maxX - size.width))
        let y = max(frame.minY, min(mouse.y - size.height - 10, frame.maxY - size.height))
        window.setFrameOrigin(NSPoint(x: x, y: y))
        window.orderFrontRegardless()
        let work = DispatchWorkItem { choose(nil) }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
    }
}
