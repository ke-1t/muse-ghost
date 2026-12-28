// MuseGhost for Mac: CGEvent mouse/keyboard input, Japanese clipboard-paste
// fallback (Cmd+V), and NSWorkspace application launching. Apache-2.0.
import AppKit
import CoreGraphics
import Foundation

/// Pure coordinate conversion from 0...1 upright fractions to display points.
enum GhostMacCoordinates {
    static func screenPoint(x: Double, y: Double, in bounds: CGRect) -> CGPoint {
        let clampedX = min(max(x, 0), 0.999)
        let clampedY = min(max(y, 0), 0.999)
        return CGPoint(
            x: bounds.origin.x + clampedX * bounds.width,
            y: bounds.origin.y + clampedY * bounds.height
        )
    }
}

/// Delivers validated `GhostMacAction` primitives on macOS.
enum GhostMacInput {
    static func perform(_ action: GhostMacAction) async throws {
        switch action {
        case .click(let x, let y, let button, let clicks, let modifiers):
            try requireAccessibility()
            try await click(x: x, y: y, button: button, clicks: clicks, modifiers: modifiers)
        case .type(let plan):
            try requireAccessibility()
            try await type(plan)
        case .key(let key, let repeatCount):
            try requireAccessibility()
            try await pressKey(key, repeatCount: repeatCount)
        case .open(let target):
            try await openApplication(target)
        }
    }

    private static func requireAccessibility() throws {
        guard GhostMacPermissions.hasAccessibility() else {
            throw GhostPhoneError(
                "Accessibility permission is missing. Grant it in System Settings › Privacy & Security › Accessibility."
            )
        }
    }

    private static func cgFlags(for modifiers: [GhostMacModifier]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for mod in modifiers {
            switch mod {
            case .cmd: flags.insert(.maskCommand)
            case .shift: flags.insert(.maskShift)
            case .alt: flags.insert(.maskAlternate)
            case .ctrl: flags.insert(.maskControl)
            case .fn: flags.insert(.maskSecondaryFn)
            }
        }
        return flags
    }

    // MARK: - Mouse click

    private static func click(
        x: Double,
        y: Double,
        button: GhostMacMouseButton,
        clicks: Int,
        modifiers: [GhostMacModifier]
    ) async throws {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        guard bounds.width > 0, bounds.height > 0 else {
            throw GhostPhoneError("main display bounds unavailable")
        }
        let point = GhostMacCoordinates.screenPoint(x: x, y: y, in: bounds)
        let flags = cgFlags(for: modifiers)

        let cgButton: CGMouseButton
        let downType: CGEventType
        let upType: CGEventType
        switch button {
        case .left:
            cgButton = .left
            downType = .leftMouseDown
            upType = .leftMouseUp
        case .right:
            cgButton = .right
            downType = .rightMouseDown
            upType = .rightMouseUp
        case .middle:
            cgButton = .center
            downType = .otherMouseDown
            upType = .otherMouseUp
        }

        if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: cgButton) {
            move.flags = flags
            move.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(15))
        }

        for count in 1...clicks {
            guard let down = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: point, mouseButton: cgButton),
                  let up = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: point, mouseButton: cgButton) else {
                throw GhostPhoneError("could not create mouse event")
            }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            down.flags = flags
            up.flags = flags
            down.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(15))
            up.post(tap: .cghidEventTap)
            if count < clicks {
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    // MARK: - Typing (ASCII direct + Japanese/multiline paste fallback)

    private static func type(_ plan: GhostMacTypingPlan) async throws {
        switch plan.method {
        case .direct:
            try await typeDirectUnicode(plan.text)
        case .paste:
            try await typeViaPasteboard(plan.text)
        }
        if plan.submit {
            try? await Task.sleep(for: .milliseconds(30))
            try postKey(code: GhostMacKey.returnKeyCode, flags: [])
        }
    }

    private static func typeDirectUnicode(_ text: String) async throws {
        // CGEventKeyboardSetUnicodeString supports up to 20 UTF-16 code units per event.
        let units = Array(text.utf16)
        let chunkSize = 16
        var offset = 0
        while offset < units.count {
            let end = min(offset + chunkSize, units.count)
            var slice = Array(units[offset..<end])
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
                throw GhostPhoneError("could not create keyboard event")
            }
            down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
            up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            offset = end
            if offset < units.count {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    /// Writes text to the general pasteboard, triggers Cmd+V, waits briefly for
    /// the focused app to consume it, and restores the prior plain-text clipboard
    /// value if nothing else modified the pasteboard in the meantime.
    private static func typeViaPasteboard(_ text: String) async throws {
        let (previousString, writtenCount): (String?, Int) = await MainActor.run {
            let pb = NSPasteboard.general
            let prior = pb.string(forType: .string)
            pb.clearContents()
            pb.setString(text, forType: .string)
            return (prior, pb.changeCount)
        }
        try? await Task.sleep(for: .milliseconds(25))
        try postKey(code: GhostMacKey.vKeyCode, flags: .maskCommand)
        try? await Task.sleep(for: .milliseconds(140))
        await MainActor.run {
            let pb = NSPasteboard.general
            guard pb.changeCount == writtenCount, let previousString else { return }
            pb.clearContents()
            pb.setString(previousString, forType: .string)
        }
    }

    // MARK: - Key / shortcut

    private static func pressKey(_ key: GhostMacKey, repeatCount: Int) async throws {
        let flags = cgFlags(for: key.modifiers)
        for index in 0..<repeatCount {
            try postKey(code: key.keyCode, flags: flags)
            if index + 1 < repeatCount {
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    private static func postKey(code: UInt16, flags: CGEventFlags) throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: false) else {
            throw GhostPhoneError("could not create keyboard event")
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    // MARK: - Application opening

    private static func openApplication(_ target: GhostMacAppTarget) async throws {
        switch target {
        case .bundleID(let bundleID):
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                throw GhostPhoneError("application '\(bundleID)' not found")
            }
            try await launch(url: url, label: bundleID)

        case .name(let name):
            let activatedRunning: Bool = await MainActor.run {
                let lower = name.lowercased()
                if let running = NSWorkspace.shared.runningApplications.first(where: {
                    $0.localizedName?.lowercased() == lower && !$0.isTerminated
                }) {
                    return running.activate()
                }
                return false
            }
            if activatedRunning { return }
            guard let url = findApplicationURL(named: name) else {
                throw GhostPhoneError("application '\(name)' not found")
            }
            try await launch(url: url, label: name)
        }
    }

    private static func launch(url: URL, label: String) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        } catch {
            throw GhostPhoneError("could not open '\(label)'")
        }
    }

    private static func findApplicationURL(named name: String) -> URL? {
        let fm = FileManager.default
        let targetFile = (name + ".app").lowercased()
        let homeApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        let searchRoots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            homeApps,
        ]

        // Direct match first.
        for root in searchRoots {
            let direct = root.appendingPathComponent(name + ".app", isDirectory: true)
            if fm.fileExists(atPath: direct.path) {
                return direct
            }
        }

        // Case-insensitive search at top level and one subfolder deep.
        for root in searchRoots {
            guard let entries = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for entry in entries {
                if entry.lastPathComponent.lowercased() == targetFile {
                    return entry
                }
            }
            for entry in entries where !entry.lastPathComponent.lowercased().hasSuffix(".app") {
                guard let subEntries = try? fm.contentsOfDirectory(
                    at: entry,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for sub in subEntries where sub.lastPathComponent.lowercased() == targetFile {
                    return sub
                }
            }
        }
        return nil
    }
}
