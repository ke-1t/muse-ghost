// MuseGhost for Mac: ScreenCaptureKit main-display capture, Vision OCR,
// Accessibility control extraction, and TCC permission checks. Apache-2.0.
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Vision

/// Checks and requests the two manual macOS TCC permissions MuseGhost needs.
enum GhostMacPermissions {
    static func hasScreenRecording() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    static func requestScreenRecording() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    static func hasAccessibility() -> Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    static func requestAccessibility() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openScreenRecordingSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    static func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}

/// Captures the main display's upright frame via ScreenCaptureKit, runs Vision
/// OCR + bounded Accessibility control collection, and encodes JPEG on demand
/// inside the shared 256 KiB control budget.
enum GhostMacScreenCapture {
    /// Captures the main display in `mode` (`ocr` | `image` | `both`).
    /// Multi-display: main display only in v1.
    static func capture(mode: GhostScreenMode) async throws -> GhostScreenCapture {
        guard GhostMacPermissions.hasScreenRecording() else {
            throw GhostPhoneError(
                "Screen Recording permission is missing. Grant it in System Settings › Privacy & Security › Screen & System Audio Recording."
            )
        }
        let image = try await captureMainDisplayImage()
        guard ScreenFrame.hasContrast(image) else {
            throw GhostPhoneError("screen frame is blank or unavailable")
        }

        switch mode {
        case .ocr:
            async let ocrLines = recognizeText(in: image)
            async let axControls = collectFrontmostControls()
            let lines = await ocrLines
            let controls = await axControls
            let text = GhostScreen.formatOCR(lines: lines, controls: controls)
            return GhostScreenCapture(mode: .ocr, text: text, controls: controls, jpeg: nil)

        case .image:
            let budget = GhostScreen.jpegByteBudget(ocrText: "")
            let jpeg = await Task.detached(priority: .userInitiated) {
                GhostScreen.encodeJPEG(image, maxBytes: budget)
            }.value
            guard let jpeg else {
                throw GhostPhoneError("could not encode screen image within 256 KiB budget")
            }
            return GhostScreenCapture(mode: .image, text: nil, controls: [], jpeg: jpeg)

        case .both:
            async let ocrLines = recognizeText(in: image)
            async let axControls = collectFrontmostControls()
            let lines = await ocrLines
            let controls = await axControls
            let text = GhostScreen.formatOCR(lines: lines, controls: controls)
            let budget = GhostScreen.jpegByteBudget(ocrText: text, controls: controls)
            let jpeg = await Task.detached(priority: .userInitiated) {
                GhostScreen.encodeJPEG(image, maxBytes: budget)
            }.value
            guard let jpeg else {
                throw GhostPhoneError("could not encode screen image within 256 KiB budget")
            }
            return GhostScreenCapture(mode: .both, text: text, controls: controls, jpeg: jpeg)
        }
    }

    /// Captures the main display (`CGMainDisplayID()`) via ScreenCaptureKit.
    private static func captureMainDisplayImage() async throws -> CGImage {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw GhostPhoneError("ScreenCaptureKit failed; verify Screen Recording permission in System Settings")
        }
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
            throw GhostPhoneError("main display is unavailable")
        }

        let displayWidth = max(1, display.width)
        let displayHeight = max(1, display.height)
        let pixelWidth = CGDisplayCopyDisplayMode(display.displayID)?.pixelWidth ?? (displayWidth * 2)
        let scale = max(1.0, min(2.0, Double(pixelWidth) / Double(displayWidth)))
        let targetWidth = min(Int((Double(displayWidth) * scale).rounded()), 2560)
        let targetHeight = max(1, Int((Double(displayHeight) * (Double(targetWidth) / Double(displayWidth))).rounded()))

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = targetWidth
        config.height = targetHeight
        config.showsCursor = false

        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw GhostPhoneError("could not capture main display frame")
        }
    }

    /// Runs Vision text recognition across the full upright frame (including
    /// macOS menu bar and window toolbars) and returns 0...1 top-left lines.
    private static func recognizeText(in image: CGImage) async -> [GhostOCRLine] {
        await Task.detached(priority: .userInitiated) {
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.minimumTextHeightFraction = 0.005
            let known = request.supportedRecognitionLanguages
            let own = Locale.preferredLanguages.map(Locale.Language.init).compactMap { want in
                known.first { $0.languageCode == want.languageCode && ($0.script == want.script || $0.languageCode != .chinese) }
            }
            request.recognitionLanguages = own + (own.contains { $0.languageCode == .english } ? [] : [Locale.Language(identifier: "en-US")])

            guard let observations = try? await request.perform(on: image) else { return [] }
            let raw = observations.compactMap { line -> GhostOCRLine? in
                guard let best = line.topCandidates(1).first, best.confidence > 0.25 else { return nil }
                let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                let box = line.boundingBox.cgRect
                return GhostOCRLine(
                    text: text,
                    x: Double(box.midX),
                    y: Double(1.0 - box.midY)
                )
            }
            return raw.sorted { a, b in
                abs(a.y - b.y) > 0.012 ? a.y < b.y : a.x < b.x
            }
        }.value
    }

    /// Bounded Accessibility walk over the frontmost application's focused window
    /// (when Accessibility permission is granted). Returns empty array if
    /// Accessibility is not granted.
    private static func collectFrontmostControls() async -> [GhostControlItem] {
        guard GhostMacPermissions.hasAccessibility() else { return [] }
        let frontPID: pid_t? = await MainActor.run {
            NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        guard let pid = frontPID else { return [] }
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        guard mainBounds.width > 0, mainBounds.height > 0 else { return [] }

        return await Task.detached(priority: .userInitiated) {
            collectControls(pid: pid, displayBounds: mainBounds, maxCount: GhostScreen.maxControls)
        }.value
    }

    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXSearchField",
        "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXTab", "AXMenuItem", "AXSlider", "AXDisclosureTriangle",
        "AXComboBox", "AXSegmentedControl", "AXIncrementor",
    ]

    private static func collectControls(
        pid: pid_t,
        displayBounds: CGRect,
        maxCount: Int
    ) -> [GhostControlItem] {
        let appElement = AXUIElementCreateApplication(pid)
        var roots = [AXUIElement]()
        if let focused = copyElement(appElement, attribute: kAXFocusedWindowAttribute) {
            roots.append(focused)
        } else if let windows = copyElementArray(appElement, attribute: kAXWindowsAttribute), let first = windows.first {
            roots.append(first)
        }
        guard !roots.isEmpty else { return [] }

        var queue: [(element: AXUIElement, depth: Int)] = roots.map { ($0, 0) }
        var head = 0
        var visited = 0
        let maxVisited = 400
        let maxDepth = 8
        var out = [GhostControlItem]()
        var seen = Set<String>()

        while head < queue.count, visited < maxVisited, out.count < maxCount {
            let (element, depth) = queue[head]
            head += 1
            visited += 1

            let role = copyString(element, attribute: kAXRoleAttribute) ?? ""
            let isInteractive = interactiveRoles.contains(role) || hasPressAction(element)

            if isInteractive, let frame = copyFrame(element), frame.width > 1, frame.height > 1 {
                let cx = (frame.midX - displayBounds.origin.x) / displayBounds.width
                let cy = (frame.midY - displayBounds.origin.y) / displayBounds.height
                if cx.isFinite, cy.isFinite, (0...1).contains(cx), (0...1).contains(cy),
                   let label = controlLabel(element), !label.isEmpty {
                    let trimmed = String(label.prefix(90))
                    let nx = min(max(cx, 0), 0.999)
                    let ny = min(max(cy, 0), 0.999)
                    let key = "\(trimmed)|\(Int((nx * 100).rounded()))|\(Int((ny * 100).rounded()))"
                    if seen.insert(key).inserted {
                        let toggleState: Bool? = (role == "AXCheckBox" || role == "AXRadioButton")
                            ? copyBoolValue(element, attribute: kAXValueAttribute)
                            : nil
                        let chosen = copyBoolValue(element, attribute: kAXSelectedAttribute)
                        out.append(GhostControlItem(
                            label: trimmed,
                            x: nx,
                            y: ny,
                            on: toggleState,
                            back: nil,
                            chosen: chosen == true ? true : nil
                        ))
                    }
                }
            }

            if depth < maxDepth, let children = copyElementArray(element, attribute: kAXChildrenAttribute) {
                for child in children.prefix(60) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return out
    }

    private static func copyAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success else { return nil }
        return value
    }

    private static func copyElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        guard let raw = copyAttribute(element, attribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func copyElementArray(_ element: AXUIElement, attribute: String) -> [AXUIElement]? {
        guard let raw = copyAttribute(element, attribute) as? [Any] else { return nil }
        return raw.compactMap { item -> AXUIElement? in
            let ref = item as AnyObject
            guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return (ref as! AXUIElement)
        }
    }

    private static func copyString(_ element: AXUIElement, attribute: String) -> String? {
        guard let raw = copyAttribute(element, attribute) as? String else { return nil }
        let cleaned = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func copyBoolValue(_ element: AXUIElement, attribute: String) -> Bool? {
        guard let num = copyAttribute(element, attribute) as? NSNumber else { return nil }
        return num.intValue != 0
    }

    private static func hasPressAction(_ element: AXUIElement) -> Bool {
        var actionsRef: CFArray?
        guard AXUIElementCopyActionNames(element, &actionsRef) == .success,
              let actions = actionsRef as? [String] else { return false }
        return actions.contains(kAXPressAction)
    }

    private static func controlLabel(_ element: AXUIElement) -> String? {
        if let title = copyString(element, attribute: kAXTitleAttribute) { return title }
        if let desc = copyString(element, attribute: kAXDescriptionAttribute) { return desc }
        if let help = copyString(element, attribute: kAXHelpAttribute) { return help }
        if let val = copyString(element, attribute: kAXValueAttribute), val.count <= 60 { return val }
        return nil
    }

    private static func copyFrame(_ element: AXUIElement) -> CGRect? {
        guard let posRaw = copyAttribute(element, kAXPositionAttribute),
              let sizeRaw = copyAttribute(element, kAXSizeAttribute),
              CFGetTypeID(posRaw) == AXValueGetTypeID(),
              CFGetTypeID(sizeRaw) == AXValueGetTypeID() else { return nil }
        let posVal = posRaw as! AXValue
        let sizeVal = sizeRaw as! AXValue
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetType(posVal) == .cgPoint,
              AXValueGetType(sizeVal) == .cgSize,
              AXValueGetValue(posVal, .cgPoint, &point),
              AXValueGetValue(sizeVal, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
}
