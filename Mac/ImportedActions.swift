import AppKit
import Vision

/// Clipboard transformations happen only on explicit invocation.
enum ImportedActions {
    static func transform(_ op: String, _ text: String) -> String? {
        switch op {
        case "Uppercase": return text.uppercased()
        case "Lowercase": return text.lowercased()
        case "LowercaseFirst": return text.prefix(1).lowercased() + text.dropFirst()
        case "UppercaseFirst": return text.prefix(1).uppercased() + text.dropFirst()
        case "RemoveStyles": return text
        case "Capitalize", "TitleCase":
            let minor: Set<String> = [
                "a", "an", "and", "as", "at", "but", "by", "for", "in", "is", "nor", "of", "on", "or", "the", "to",
                "with",
            ]
            let words = text.matches(of: #/[\p{L}\p{N}][\p{L}\p{N}’']*/#)
            var result = ""
            var start = text.startIndex
            for (index, match) in words.enumerated() {
                result += text[start..<match.range.lowerBound]
                let word = String(text[match.range])
                let lowercase = op == "TitleCase" && index > 0 && index + 1 < words.count && minor.contains(word)
                result += lowercase ? word : word.prefix(1).uppercased() + word.dropFirst()
                start = match.range.upperBound
            }
            return result + text[start...]
        default: return nil
        }
    }

    @MainActor static func copy(_ text: String) throws {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(text, forType: .string) else {
            throw Problem("Cannot update the clipboard.")
        }
    }

    @MainActor static func parameter() throws -> String {
        let prompt = NSAlert()
        prompt.messageText = "Enter the effect name"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        prompt.accessoryView = field
        prompt.addButton(withTitle: "Continue")
        prompt.addButton(withTitle: "Cancel")
        prompt.window.initialFirstResponder = field
        guard prompt.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty else {
            throw CancellationError()
        }
        return field.stringValue
    }

    @MainActor static func filter(_ op: String) async throws {
        let board = NSPasteboard.general
        let revision = board.changeCount
        guard Clip.readable(board) else { throw Problem("The clipboard is empty, private or unavailable.") }
        if ["FlipHorizontal", "FlipVertical", "RotateCW", "RotateCCW", "Rotate180", "ScaleTo", "SetDPI", "ocr"]
            .contains(op)
        {
            guard let image = NSImage(pasteboard: board),
                let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else {
                throw Problem("Copy an image first.")
            }
            if op == "ocr" {
                let text = try await Task.detached(priority: .userInitiated) {
                    let request = VNRecognizeTextRequest()
                    try VNImageRequestHandler(cgImage: source).perform([request])
                    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(
                        separator: "\n")
                }.value
                try Task.checkCancellation()
                guard !text.isEmpty, Clip.readable(board), board.changeCount == revision else {
                    throw Problem("No text found or clipboard changed.")
                }
                try copy(text)
                return
            }
            let size = image.size
            let result = try await Task.detached(priority: .userInitiated) { try transformImage(op, source, size) }
                .value
            try Task.checkCancellation()
            guard Clip.readable(board), revision == board.changeCount else {
                throw Problem("The clipboard changed. Try again.")
            }
            board.clearContents()
            guard board.writeObjects([result]) else { throw Problem("Cannot write the image.") }
            return
        }
        guard let text = board.string(forType: .string), text.utf8.count <= 262144, board.changeCount == revision else {
            throw Problem("Copy some text first.")
        }
        if op == "display" {
            let alert = NSAlert()
            alert.messageText = "Clipboard text"
            alert.informativeText = String(text.prefix(3000))
            alert.runModal()
        } else if op == "translate" {
            guard text.utf8.count <= 2000 else { throw Problem("Select up to 2,000 bytes for translation.") }
            let alert = NSAlert()
            alert.messageText = "Send clipboard text to Google Translate?"
            alert.informativeText = "This opens your browser with the text in the web address."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Translate")
            guard alert.runModal() == .alertSecondButtonReturn else { throw CancellationError() }
            try Task.checkCancellation()
            guard Clip.readable(board), board.changeCount == revision else { throw Problem("Clipboard changed.") }
            var url = URLComponents(string: "https://translate.google.com/")
            url?.queryItems = [
                URLQueryItem(name: "sl", value: "auto"), URLQueryItem(name: "tl", value: "en"),
                URLQueryItem(name: "text", value: text),
            ]
            guard let address = url?.url, NSWorkspace.shared.open(address) else {
                throw Problem("Cannot open Translate.")
            }
        } else if let result = transform(op, text) {
            try copy(result)
        } else {
            throw Problem("Unknown clipboard transformation.")
        }
    }

    static func transformImage(_ op: String, _ source: CGImage, _ size: CGSize) throws -> NSImage {
        let swap = op == "RotateCW" || op == "RotateCCW"
        let factor = op == "ScaleTo" ? 2 : 1
        let w = max(1, source.width / factor)
        let h = max(1, source.height / factor)
        let width = swap ? h : w
        let height = swap ? w : h
        guard width * height <= 64_000_000,
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            throw Problem("Image is too large.")
        }
        context.interpolationQuality = .high
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        switch op {
        case "RotateCW": context.rotate(by: -.pi / 2)
        case "RotateCCW": context.rotate(by: .pi / 2)
        case "Rotate180": context.rotate(by: .pi)
        case "FlipHorizontal": context.scaleBy(x: -1, y: 1)
        case "FlipVertical": context.scaleBy(x: 1, y: -1)
        default: break
        }
        context.draw(source, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        guard let result = context.makeImage() else { throw Problem("Cannot transform this image.") }
        let nominal = CGSize(width: width, height: height)
        let outputSize = CGSize(
            width: (swap ? size.height : size.width) / CGFloat(factor),
            height: (swap ? size.width : size.height) / CGFloat(factor))
        return NSImage(cgImage: result, size: op == "SetDPI" ? nominal : outputSize)
    }
}
