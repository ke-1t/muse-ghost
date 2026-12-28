// MuseGhost: bounded screen JPEG encoding and 0...1 upright OCR formatting
// for phone.screen results within the 256 KiB /api/gadget/control budget.
// New code for this fork, Apache-2.0.
import CoreGraphics
import Foundation

enum GhostScreen {
    /// Maximum UTF-8 bytes kept for OCR text so recognized text never crowds
    /// out the JPEG inside the 256 KiB /api/gadget/control frame budget.
    static let maxTextBytes = 12_000
    /// Target maximum raw JPEG size before base64 expansion (~200 KB base64).
    static let defaultMaxJPEGBytes = 150_000

    /// Resolution and JPEG quality steps tried in order until the encoded image
    /// fits within the byte budget.
    static let ladder: [(tall: Int, quality: Double)] = [
        (1024, 0.65),
        (800, 0.55),
        (640, 0.45),
        (480, 0.35),
        (360, 0.25),
    ]

    /// Formats Vision `ScreenRead` output using 0...1 fractions of the upright
    /// screen so coordinates match `phone.tap` and `phone.swipe` directly.
    static func formatOCR(_ read: ScreenRead, maxBytes: Int = maxTextBytes) -> String {
        guard maxBytes > 0 else { return "" }
        var lines = [String]()
        var usedBytes = 0
        for (index, item) in read.items.prefix(110).enumerated() {
            let state = item.on.map { $0 ? " [switch is on]" : " [switch is off]" } ?? ""
            let spot = (item.on != nil && item.knob != .zero) ? item.knob : item.spot
            let x = min(max(Double(spot.x), 0), 0.999)
            let y = min(max(Double(spot.y), 0), 0.999)
            let coords = String(format: "(%.3f, %.3f)", x, y)
            let line = "\(index + 1). \(item.text.prefix(90))\(state) \(coords)"
            let addition = line.utf8.count + (lines.isEmpty ? 0 : 1)
            if usedBytes + addition > maxBytes { break }
            lines.append(line)
            usedBytes += addition
        }
        if read.typing {
            let suffix = "The keyboard is open: a text field is active."
            let addition = suffix.utf8.count + (lines.isEmpty ? 0 : 1)
            if usedBytes + addition <= maxBytes {
                lines.append(suffix)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Maximum raw JPEG bytes that leave room for base64 (4/3x), JSON framing,
    /// and escaped OCR text inside `maxFrameBytes`.
    static func jpegByteBudget(
        ocrText: String,
        maxFrameBytes: Int = GhostControlFraming.maxControlMessageBytes
    ) -> Int {
        // Reserve 4 KiB for JSON envelope + 4-byte length prefix, plus 2x OCR
        // UTF-8 byte count for worst-case JSON string escaping.
        let overhead = 4096 + ocrText.utf8.count * 2
        let remainingForBase64 = max(0, maxFrameBytes - overhead)
        let maxRaw = (remainingForBase64 / 4) * 3
        return min(defaultMaxJPEGBytes, maxRaw)
    }

    /// Encodes `image` to a bounded JPEG using the existing `ScreenPatch.photo`
    /// pipeline, refusing blank/hidden frames via `ScreenFrame.hasContrast`.
    static func encodeJPEG(_ image: CGImage, maxBytes: Int = defaultMaxJPEGBytes) -> Data? {
        guard maxBytes >= 1024, ScreenFrame.hasContrast(image) else { return nil }
        for (tall, quality) in ladder {
            guard let photo = ScreenPatch.photo(image, tall: tall, quality: quality) else { continue }
            if photo.data.count <= maxBytes {
                return photo.data
            }
        }
        return nil
    }
}
