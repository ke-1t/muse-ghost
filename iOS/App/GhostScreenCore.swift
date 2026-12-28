// MuseGhost: shared bounded screen JPEG encoding and 0...1 OCR + controls formatting
// within the 256 KiB /api/gadget/control budget. Used by both iPhone and Mac targets.
// Apache-2.0.
import CoreGraphics
import Foundation

/// One OCR line with 0...1 top-left screen coordinates.
struct GhostOCRLine: Sendable, Equatable {
    let text: String
    let x: Double
    let y: Double
    let on: Bool?

    init(text: String, x: Double, y: Double, on: Bool? = nil) {
        self.text = text
        self.x = min(max(x, 0), 0.999)
        self.y = min(max(y, 0), 0.999)
        self.on = on
    }
}

enum GhostScreen {
    /// Maximum UTF-8 bytes kept for OCR text (plus control names summary) so
    /// recognized text never crowds out the JPEG inside the 256 KiB frame budget.
    static let maxTextBytes = 12_000
    /// Maximum interactive controls included in a structured `controls` array.
    static let maxControls = 80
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

    /// Formats OCR lines (plus optional accessibility controls) using 0...1
    /// fractions of the upright screen so coordinates match click/tap directly.
    static func formatOCR(
        lines ocrLines: [GhostOCRLine],
        typing: Bool = false,
        controls: [GhostControlItem] = [],
        maxBytes: Int = maxTextBytes
    ) -> String {
        guard maxBytes > 0 else { return "" }
        var lines = [String]()
        var usedBytes = 0
        func appendLine(_ line: String) -> Bool {
            let addition = line.utf8.count + (lines.isEmpty ? 0 : 1)
            guard usedBytes + addition <= maxBytes else { return false }
            lines.append(line)
            usedBytes += addition
            return true
        }

        for (index, item) in ocrLines.prefix(110).enumerated() {
            let state = item.on.map { $0 ? " [switch is on]" : " [switch is off]" } ?? ""
            let coords = String(format: "(%.3f, %.3f)", item.x, item.y)
            let line = "\(index + 1). \(item.text.prefix(90))\(state) \(coords)"
            if !appendLine(line) { break }
        }
        if typing {
            _ = appendLine("The keyboard is open: a text field is active.")
        }
        if !controls.isEmpty {
            let header = "Controls:"
            if appendLine(header) {
                var addedControl = false
                for control in controls {
                    var tags = [String]()
                    if let on = control.on {
                        tags.append(on ? "[switch is on]" : "[switch is off]")
                    }
                    if control.back == true { tags.append("[back]") }
                    if control.chosen == true { tags.append("[selected]") }
                    let suffix = tags.isEmpty ? "" : " " + tags.joined(separator: " ")
                    let coords = String(format: "(%.3f, %.3f)", control.x, control.y)
                    let line = "- \(control.label)\(suffix) \(coords)"
                    if !appendLine(line) { break }
                    addedControl = true
                }
                if !addedControl {
                    _ = lines.popLast()
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Estimates UTF-8 JSON bytes occupied by structured `controls` entries so
    /// JPEG encoding stays comfortably inside the 256 KiB frame limit in `both` mode.
    static func estimatedControlBytes(_ controls: [GhostControlItem]) -> Int {
        controls.reduce(0) { sum, item in
            sum + item.label.utf8.count * 2 + 64
        }
    }

    /// Maximum raw JPEG bytes that leave room for base64 (4/3x), JSON framing,
    /// escaped OCR text, and optional structured controls inside `maxFrameBytes`.
    static func jpegByteBudget(
        ocrText: String,
        controls: [GhostControlItem] = [],
        maxFrameBytes: Int = GhostControlFraming.maxControlMessageBytes
    ) -> Int {
        // Reserve 4 KiB for JSON envelope + 4-byte length prefix, plus 2x OCR
        // UTF-8 byte count for worst-case JSON string escaping.
        let overhead = 4096 + ocrText.utf8.count * 2 + estimatedControlBytes(controls)
        let remainingForBase64 = max(0, maxFrameBytes - overhead)
        let maxRaw = (remainingForBase64 / 4) * 3
        return min(defaultMaxJPEGBytes, maxRaw)
    }

    /// Encodes `image` to a bounded JPEG using `ScreenPatch.photo`, refusing
    /// blank/hidden frames via `ScreenFrame.hasContrast`.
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
