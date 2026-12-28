import Foundation

/// Who runs the phone.
enum Brain: String, CaseIterable, Sendable {
    /// MuseGhost fork: `ghost` (the owner's Muse, via the gadget layer in
    /// GhostGadget.swift) is the default and only selectable brain. The upstream
    /// on-device Local model (Sico-GUI 4B via PhoneMind) serves as an executor
    /// under Muse for `phone.task`, not as a user-selectable brain. Upstream
    /// cases stay so stored settings decode cleanly.
    case ghost, skydive, mix, phone
    private static let slot = "brain"
    static var chosen: Self {
        get { .ghost }
        set { _ = newValue; UserDefaults.standard.set(Self.ghost.rawValue, forKey: slot) }
    }
    var routed: Bool { self == .mix }
    /// MuseGhost handles input steps itself.
    var own: Bool { self != .skydive }
    /// What the app calls it in a sentence or on a button.
    var name: String { self == .ghost ? "Muse" : "MuseGhost" }
    /// What a session needs first.
    var account: String {
        switch self {
        case .ghost: "Muse"
        case .phone: "the on-device executor"
        case .skydive, .mix: "Muse"
        }
    }
    var missing: String {
        switch self {
        case .ghost: "Pair with Muse"
        case .phone: "Set up executor"
        case .skydive, .mix: "Pair with Muse"
        }
    }
    var title: String {
        switch self {
        case .ghost: "Muse"
        case .phone: "Executor"
        case .skydive, .mix: "Muse"
        }
    }
}
