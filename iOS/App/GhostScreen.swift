// MuseGhost: iOS-specific ControlNames and ScreenRead adapters extending the
// shared GhostScreen codec in GhostScreenCore.swift. Apache-2.0.
import CoreGraphics
import Foundation

extension GhostScreen {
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
        let lines = read.items.map { item -> GhostOCRLine in
            let spot = (item.on != nil && item.knob != .zero) ? item.knob : item.spot
            return GhostOCRLine(
                text: item.text,
                x: Double(spot.x),
                y: Double(spot.y),
                on: item.on
            )
        }
        return formatOCR(lines: lines, typing: read.typing, controls: controls, maxBytes: maxBytes)
    }
}
