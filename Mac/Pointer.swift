import AppKit
import ImageIO
import ScreenCaptureKit

struct ReferenceImage {
    let image: CGImage
    let offset: CGPoint
    let tolerance: Int
    init(_ value: String) throws {
        let parts = value.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 4, let x = Int(parts[0]), let y = Int(parts[1]), let t = Int(parts[2]),
            (0...30).contains(t), let bytes = Data(base64Encoded: String(parts[3])), bytes.count <= 49152,
            let src = CGImageSourceCreateWithData(bytes as CFData, nil),
            let info = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
            (3...1024).contains(w), (3...512).contains(h), let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { throw Problem("Invalid reference image. Choose a small screen detail.") }
        self.image = image
        offset = CGPoint(x: x, y: y)
        tolerance = t
    }
}

struct GrayImage {
    let width, height: Int
    var pixels: [UInt8]
    init(width: Int, height: Int, pixels: [UInt8]) throws {
        guard width > 0, height > 0, width <= 32768, height <= 32768, width * height == pixels.count else {
            throw Problem("Invalid image dimensions.")
        }
        self.width = width
        self.height = height
        self.pixels = pixels
    }
    init(_ image: CGImage, divisor: CGFloat = 1) throws {
        let w = Int((CGFloat(image.width) / divisor).rounded())
        let h = Int((CGFloat(image.height) / divisor).rounded())
        guard w > 0, h > 0, w * h <= 70_000_000 else { throw Problem("Unsupported display size.") }
        var bytes = [UInt8](repeating: 0, count: w * h)
        try bytes.withUnsafeMutableBytes { raw in
            guard
                let context = CGContext(
                    data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { throw Problem("Could not read image pixels.") }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        try self.init(width: w, height: h, pixels: bytes)
    }
    /// Reject featureless patches and ambiguous matches. Sparse high-contrast probes
    /// keep the full comparison out of the inner loop for unrelated pixels.
    func find(_ ref: GrayImage, tolerance: Int) -> [CGPoint] {
        guard ref.width <= width, ref.height <= height, let lo = ref.pixels.min(), let hi = ref.pixels.max(),
            Int(hi) - Int(lo) > 40
        else { return [] }
        let bright = ref.pixels.indices.filter { Int(ref.pixels[$0]) >= Int(hi) - 18 }
        let dark = ref.pixels.indices.filter { Int(ref.pixels[$0]) <= Int(lo) + 18 }
        let rare = bright.count < dark.count ? bright : dark
        let other = bright.count < dark.count ? dark : bright
        let probes = [
            rare[rare.count / 2], other[other.count / 2], rare[0], rare[rare.count - 1], rare[rare.count / 4],
            other[other.count / 4],
        ]
        .map { ($0 / ref.width * width + $0 % ref.width, Int(ref.pixels[$0])) }
        var results = [CGPoint]()
        let gate = max(5, tolerance * 3)
        let maxTotal = max(1, tolerance) * ref.pixels.count
        for y in 0...(height - ref.height) {
            if Task.isCancelled { return [] }
            candidate: for x in 0...(width - ref.width) {
                let start = y * width + x
                for (index, value) in probes where abs(Int(pixels[start + index]) - value) > gate { continue candidate }
                var sum = 0
                var miss = 0
                for j in 0..<ref.height {
                    let line = start + j * width
                    for i in 0..<ref.width {
                        let error = abs(Int(pixels[line + i]) - Int(ref.pixels[j * ref.width + i]))
                        sum += error
                        if error > gate { miss += 1 }
                        if sum > maxTotal || miss > ref.pixels.count / 40 { continue candidate }
                    }
                }
                if results.isEmpty || abs(Int(results[0].x) - x) > 2 || abs(Int(results[0].y) - y) > 2 {
                    results.append(CGPoint(x: x, y: y))
                }
                if results.count == 2 { return results }
            }
        }
        return results
    }
}

enum Pointer {
    struct Mark {
        let point: CGPoint
        var box: CGRect?
        var end: CGPoint?
    }
    static func region(point: CGPoint, dimensions: CGSize, scale: CGFloat, divisor: CGFloat, bounds: CGRect) -> CGRect {
        let ratio = divisor / scale
        return CGRect(
            x: bounds.minX + point.x * ratio, y: bounds.minY + point.y * ratio,
            width: dimensions.width * ratio, height: dimensions.height * ratio)
    }
    static func appKitPoint(_ point: CGPoint, height: CGFloat) -> CGPoint { CGPoint(x: point.x, y: height - point.y) }
    static func locate(_ specification: String, pid: pid_t) async throws -> Mark {
        guard CGPreflightScreenCaptureAccess() else {
            throw Problem("Allow Screen Recording for Keyloom to find the effect search field.")
        }
        let ref = try ReferenceImage(specification)
        let pattern = try GrayImage(ref.image)
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let app = content.applications.first(where: { $0.processID == pid }) else {
            throw Problem("Target app is unavailable.")
        }
        let windows = content.windows.filter { $0.owningApplication?.processID == pid }
        for attempt in 0..<3 {
            try Task.checkCancellation()
            var matches: [Mark] = []
            for display in content.displays {
                guard windows.contains(where: { $0.frame.intersects(display.frame) }) else { continue }
                let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
                let config = SCStreamConfiguration()
                let scale = CGFloat(filter.pointPixelScale)
                config.width = Int(CGDisplayBounds(display.displayID).width * scale)
                config.height = Int(CGDisplayBounds(display.displayID).height * scale)
                config.showsCursor = false
                let screen = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let bounds = CGDisplayBounds(display.displayID)
                let actualScale = CGFloat(screen.width) / bounds.width
                for divisor in actualScale > 1.1 ? [CGFloat(1), actualScale] : [CGFloat(1)] {
                    let scene = try GrayImage(screen, divisor: divisor)
                    let found = scene.find(pattern, tolerance: ref.tolerance)
                    for point in found {
                        let box = region(
                            point: point, dimensions: CGSize(width: pattern.width, height: pattern.height),
                            scale: actualScale, divisor: divisor, bounds: bounds)
                        matches.append(
                            Mark(point: CGPoint(x: box.minX + ref.offset.x, y: box.minY + ref.offset.y), box: box))
                    }
                    if !found.isEmpty { break }
                }
            }
            if matches.count > 1 { throw Problem("More than one matching image. No click was sent.") }
            if let match = matches.first { return match }
            if attempt < 2 { try await Task.sleep(for: .milliseconds(120)) }
        }
        throw Problem("The search field was not found. Check the app and its layout.")
    }

    /// The read-only preview uses the same locator as the runner. It never posts an event.
    @MainActor static func preview(_ action: Action, destination: CGPoint, target: NSRunningApplication) async throws
        -> Mark
    {
        guard AXIsProcessTrusted() else { throw Problem("Allow Accessibility to verify the app under the pointer.") }
        try Runner.requireFocus(target)
        let mark: Mark
        switch action.kind {
        case "imageClick": mark = try await locate(action.value, pid: target.processIdentifier)
        case "clickAt": mark = try Mark(point: coordinates(action.value).0)
        case "dragFrom": mark = try Mark(point: coordinates(action.value).0, end: destination)
        default: throw Problem("Select a click or drag action.")
        }
        try Task.checkCancellation()
        try Runner.requireFocus(target)
        try verify(mark.point, target: target)
        if let end = mark.end { try verify(end, target: target) }
        return mark
    }

    static func coordinates(_ value: String) throws -> (CGPoint, Int) {
        let values = value.split(separator: ",").compactMap { Int($0) }
        guard values.count == 2 || values.count == 3 else { throw Problem("Invalid click coordinates.") }
        return (CGPoint(x: values[0], y: values[1]), values.count == 3 ? values[2] : 1)
    }
    static func verify(_ point: CGPoint, target: NSRunningApplication?) throws {
        let client = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(client, 0.3)
        var element: AXUIElement?
        var owner: pid_t = 0
        guard let target, target.isActive,
            AXUIElementCopyElementAtPosition(client, Float(point.x), Float(point.y), &element) == .success,
            let element, AXUIElementGetPid(element, &owner) == .success, owner == target.processIdentifier
        else { throw Problem("The pointer target is outside the selected app. Check your layout.") }
    }
    static func event(_ type: CGEventType, at point: CGPoint, count: Int = 1) throws {
        guard
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        else { throw Problem("Cannot create a pointer event.") }
        event.flags = []
        event.setIntegerValueField(.eventSourceUserData, value: eventStamp)
        event.setIntegerValueField(.mouseEventClickState, value: Int64(count))
        event.post(tap: .cghidEventTap)
    }
    @MainActor static func click(_ point: CGPoint, count: Int, target: NSRunningApplication?) async throws {
        try verify(point, target: target)
        for n in 1...count {
            try Runner.requireFocus(target)
            try event(.leftMouseDown, at: point, count: n)
            try event(.leftMouseUp, at: point, count: n)
        }
        try await Task.sleep(for: .milliseconds(60))
    }

    @MainActor static func drag(_ point: CGPoint, to destination: CGPoint, target: NSRunningApplication?) async throws {
        try verify(point, target: target)
        try verify(destination, target: target)
        var released = false
        guard let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { _ in released = true })
        else {
            throw Problem("Cannot watch for the end of the drag.")
        }
        var held = false
        defer {
            NSEvent.removeMonitor(monitor)
            if held && !released { try? event(.leftMouseUp, at: CGEvent(source: nil)?.location ?? destination) }
        }
        try event(.leftMouseDown, at: point)
        held = true
        for i in 1...10 {
            try await Task.sleep(for: .milliseconds(10))
            try Runner.requireFocus(target)
            guard !released else { return }
            let f = CGFloat(i) / 10
            try event(
                .leftMouseDragged,
                at: CGPoint(x: point.x + (destination.x - point.x) * f, y: point.y + (destination.y - point.y) * f))
        }
        for _ in 0..<500 {
            if released { return }
            try Runner.requireFocus(target)
            try await Task.sleep(for: .milliseconds(30))
        }
        throw Problem("Drag timed out. The mouse button was released.")
    }
}
