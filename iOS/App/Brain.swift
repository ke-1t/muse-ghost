import Foundation

/// Who runs the phone.
enum Brain: String, CaseIterable, Sendable {
    /// MuseGhost fork: `ghost` (the owner's Muse, via the gadget layer in
    /// GhostGadget.swift) is the default and only selectable brain. The upstream
    /// on-device Local model (Sico-GUI 4B via PhoneMind) serves as an executor
    /// under Muse for `phone.task`, not as a user-selectable brain. Skydive and
    /// OpenRouter remain disabled. Upstream cases stay so stored settings decode.
    case ghost, skydive, mix, phone
    private static let slot = "brain"
    static var chosen: Self {
        get { .ghost }
        set { _ = newValue; UserDefaults.standard.set(Self.ghost.rawValue, forKey: slot) }
    }
    var routed: Bool { self == .mix }
    /// Mobile Dive takes the steps itself, instead of Skydive.
    var own: Bool { self != .skydive }
    /// What the app calls it in a sentence or on a button.
    var name: String { self == .ghost ? "Muse" : own ? "MuseGhost" : "Skydive" }
    /// What a call needs first: an account, or the model made ready.
    var account: String {
        switch self {
        case .ghost: "Muse"
        case .skydive: "ChatGPT"
        case .mix: "OpenRouter"
        case .phone: "the AI on this iPhone"
        }
    }
    var missing: String { self == .phone ? "Get the AI ready" : "Connect \(account)" }
    var title: String {
        switch self {
        case .ghost: "Muse"
        case .skydive: "Skydive"
        case .mix: "OpenRouter"
        case .phone: "Local"
        }
    }
}
