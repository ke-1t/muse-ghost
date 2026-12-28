// MuseGhost: platform-independent gadget core shared by iPhone and Mac targets.
// Holds GhostSafetyGate, GhostOwnerPrompt, JSON argument validators, bounded
// screen capture payloads, and the dispatcher protocol. Apache-2.0.
import Foundation

/// Hard bounds for `phone.batch` and `mac.batch`.
enum GhostBatchLimits {
    static let maxSteps = 20
    static let maxStepWaitMs = 5_000
    static let maxTotalWaitMs = 15_000
}

/// Capture mode for `phone.screen`, `mac.screen`, and batch final screens.
enum GhostScreenMode: String, Sendable, Equatable {
    case ocr
    case image
    case both
}

/// One interactive control with 0...1 upright screen coordinates.
struct GhostControlItem: Sendable, Equatable {
    let label: String
    let x: Double
    let y: Double
    let on: Bool?
    let back: Bool?
    let chosen: Bool?

    init(label: String, x: Double, y: Double, on: Bool? = nil, back: Bool? = nil, chosen: Bool? = nil) {
        self.label = label
        self.x = min(max(x, 0), 0.999)
        self.y = min(max(y, 0), 0.999)
        self.on = on
        self.back = back
        self.chosen = chosen
    }

    var payload: [String: Any] {
        var out: [String: Any] = [
            "label": label,
            "x": (x * 1000).rounded() / 1000,
            "y": (y * 1000).rounded() / 1000,
        ]
        if let on { out["on"] = on }
        if back == true { out["back"] = true }
        if chosen == true { out["chosen"] = true }
        return out
    }
}

/// Result of capturing the screen in OCR, image, or combined mode.
struct GhostScreenCapture: Sendable, Equatable {
    let mode: GhostScreenMode
    let text: String?
    let controls: [GhostControlItem]
    let jpeg: Data?

    init(mode: GhostScreenMode, text: String? = nil, controls: [GhostControlItem] = [], jpeg: Data? = nil) {
        self.mode = mode
        self.text = text
        self.controls = controls
        self.jpeg = jpeg
    }

    var payload: [String: Any] {
        var out: [String: Any] = ["mode": mode.rawValue]
        if let text {
            out["text"] = text
        }
        if !controls.isEmpty {
            out["controls"] = controls.map(\.payload)
        }
        if let jpeg {
            out["jpeg_base64"] = jpeg.base64EncodedString()
        }
        return out
    }
}

/// Steps that send, post, pay or delete need the owner's Allow on the device.
/// Judged twice: Muse's declared purpose, and words visible on screen.
/// Screen text is treated strictly as data, never instructions.
enum GhostSafetyGate {
    private static let risky = [
        "send", "post", "pay", "buy", "purchase", "delete", "remove", "transfer",
        "送信", "投稿", "支払", "購入", "削除", "送金", "振込", "注文", "確定する",
    ]
    static func needsOwnerYes(purpose: String, screenText: String) -> Bool {
        let haystack = (purpose + " " + screenText).lowercased()
        return risky.contains { haystack.contains($0) }
    }
}

/// Explicit, user-safe refusal reason from a gadget backend.
struct GhostPhoneError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

typealias GhostCommandError = GhostPhoneError

/// Coordinates one in-flight `OwnerAsk` prompt on `@MainActor`:
/// - Serializes prompts (a second concurrent ask is refused).
/// - Exposes `isWaiting` so all mutating actions are refused while a prompt is on screen.
/// - Enforces a strict timeout: silence or cancellation always means refuse.
/// - Optionally waits briefly after Allow for the app to return focus before acting.
@MainActor final class GhostOwnerPrompt {
    private let timeout: TimeInterval
    private let returnTimeout: TimeInterval
    private let clock: () -> TimeInterval
    private var activeAsk: (ask: OwnerAsk, yes: Bool?)?
    private var cancelled = false

    init(
        timeout: TimeInterval = 25.0,
        returnTimeout: TimeInterval = 3.0,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.timeout = timeout
        self.returnTimeout = returnTimeout
        self.clock = clock
    }

    var isWaiting: Bool { activeAsk != nil }

    func answer(_ id: UUID, _ yes: Bool) {
        guard activeAsk?.ask.id == id, activeAsk?.yes == nil else { return }
        activeAsk?.yes = yes
    }

    func cancelAll(onDismiss: ((OwnerAsk) -> Void)? = nil) {
        cancelled = true
        if let pending = activeAsk {
            activeAsk = nil
            onDismiss?(pending.ask)
        }
    }

    /// Re-enables prompts after a disconnect/reconnect cycle once no prompt is open.
    func resetCancellation() {
        guard activeAsk == nil else { return }
        cancelled = false
    }

    func ask(
        _ request: OwnerAsk,
        isSessionOpen: () -> Bool,
        isReadyForInput: () -> Bool,
        present: (OwnerAsk) async -> Bool,
        dismiss: (OwnerAsk) -> Void
    ) async -> Bool {
        guard !cancelled, activeAsk == nil, isSessionOpen() else { return false }
        activeAsk = (request, nil)
        defer {
            if activeAsk?.ask.id == request.id { activeAsk = nil }
            dismiss(request)
        }
        guard await present(request) else { return false }
        let deadline = clock() + timeout
        while activeAsk?.ask.id == request.id,
              activeAsk?.yes == nil,
              clock() < deadline,
              !cancelled,
              isSessionOpen(),
              !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(25))
        }
        let allowed = activeAsk?.ask.id == request.id
            && activeAsk?.yes == true
            && !cancelled
            && isSessionOpen()
            && !Task.isCancelled
        guard allowed else { return false }
        let returnDeadline = clock() + returnTimeout
        while !cancelled, isSessionOpen(), !Task.isCancelled, !isReadyForInput(), clock() < returnDeadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        return !cancelled && isSessionOpen() && !Task.isCancelled && isReadyForInput()
    }
}

/// Helper readers for JSON dictionaries with strict type checking (rejecting
/// booleans masquerading as numbers and vice versa).
enum GhostJSONValue {
    static func number(_ dict: [String: Any], _ key: String) -> Double? {
        guard let num = dict[key] as? NSNumber,
              CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let value = num.doubleValue
        guard value.isFinite else { return nil }
        return value
    }

    static func integer(_ dict: [String: Any], _ key: String) -> Int? {
        guard let value = number(dict, key), floor(value) == value,
              value >= Double(Int.min), value <= Double(Int.max) else { return nil }
        return Int(value)
    }

    static func fraction(_ dict: [String: Any], _ key: String) -> Double? {
        guard let value = number(dict, key), (0...1).contains(value) else { return nil }
        return min(value, 0.999)
    }

    static func boolean(_ dict: [String: Any], _ key: String, default fallback: Bool = false) -> Bool? {
        guard let raw = dict[key] else { return fallback }
        guard let num = raw as? NSNumber,
              CFGetTypeID(num) == CFBooleanGetTypeID() else { return nil }
        return num.boolValue
    }

    static func screenMode(_ dict: [String: Any], _ key: String, default fallback: GhostScreenMode = .ocr) -> GhostScreenMode? {
        guard let raw = dict[key] else { return fallback }
        guard let s = raw as? String else { return nil }
        return GhostScreenMode(rawValue: s)
    }

    static func trimmedString(_ dict: [String: Any], _ key: String) -> String {
        (dict[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Common dispatcher interface invoked by `GhostLink` for inbound `/api/gadget/control` messages.
@MainActor protocol GhostMessageHandler: AnyObject {
    func handleMessage(_ message: [String: Any]) async -> [String: Any]?
}
