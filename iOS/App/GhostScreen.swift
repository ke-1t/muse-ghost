// MuseGhost: bounded screen JPEG encoding, 0...1 upright OCR formatting, and
// iOS ControlNames extraction for OCR-first phone.screen / phone.batch /
// phone.task results within the 256 KiB /api/gadget/control budget.
// New code for this fork, Apache-2.0.
import CoreGraphics
import Foundation

enum GhostScreen {
    /// Maximum UTF-8 bytes kept for OCR text (plus control names summary) so
    /// recognized text never crowds out the JPEG inside the 256 KiB frame budget.
    static let maxTextBytes = 12_000
    /// Maximum touchable controls included in a structured `controls` array.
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

    /// Extracts touchable iOS controls with 0...1 upright coordinates when
    /// `ControlNames` is valid and matches the screen orientation.
    static func controlItems(
        from names: ControlNames?,
        upright: Bool,
        maxCount: Int = maxControls
    ) -> [GhostControlItem] {
        guard maxCount > 0, let names, names.ok, let items = names.items else { return [] }
        if let controlsUpright = names.upright, controlsUpright != upright { return [] }
        var out = [GhostControlItem]()
        out.reserveCapacity(min(items.count, maxCount))
        var seen = Set<String>()
        for item in items where item.touched {
            let label = item.label
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            guard !label.isEmpty else { continue }
            guard item.x.isFinite, item.y.isFinite,
                  (0...1).contains(item.x), (0...1).contains(item.y) else { continue }
            let trimmed = String(label.prefix(90))
            let cx = min(max(item.x, 0), 0.999)
            let cy = min(max(item.y, 0), 0.999)
            let dedupeKey = "\(trimmed)|\(Int((cx * 100).rounded()))|\(Int((cy * 100).rounded()))"
            guard seen.insert(dedupeKey).inserted else { continue }
            out.append(GhostControlItem(
                label: trimmed,
                x: cx,
                y: cy,
                on: item.on,
                back: item.back,
                chosen: item.chosen
            ))
            if out.count >= maxCount { break }
        }
        return out
    }

    /// Formats Vision `ScreenRead` output (plus optional iOS control names) using
    /// 0...1 fractions of the upright screen so coordinates match `phone.tap`
    /// and `phone.swipe` directly.
    static func formatOCR(
        _ read: ScreenRead,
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

        for (index, item) in read.items.prefix(110).enumerated() {
            let state = item.on.map { $0 ? " [switch is on]" : " [switch is off]" } ?? ""
            let spot = (item.on != nil && item.knob != .zero) ? item.knob : item.spot
            let x = min(max(Double(spot.x), 0), 0.999)
            let y = min(max(Double(spot.y), 0), 0.999)
            let coords = String(format: "(%.3f, %.3f)", x, y)
            let line = "\(index + 1). \(item.text.prefix(90))\(state) \(coords)"
            if !appendLine(line) { break }
        }
        if read.typing {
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
