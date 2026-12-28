// MuseGhost: gadget link state and the inert call that replaces upstream
// brains. New code for this fork, Apache-2.0.
//
// TODO(transport): BLE pairing (protocol v5) and the Noise XX session to
// the Muse VM, per the public Muse Gadget SDK. Pairing cannot happen
// phone-to-itself, so first pairing goes through a Mac or second phone
// with a QR handoff, and keys land in the Keychain. Until that lands,
// `paired` stays false and nothing can invoke phone.* commands.
import Foundation

@MainActor final class GhostLink: ObservableObject {
    static let shared = GhostLink()
    /// True once pairing material exists in the Keychain. Never set from
    /// the network; only the pairing flow may flip it.
    @Published private(set) var paired = false
    @Published private(set) var connected = false

    private init() {}
}

/// A PhoneCall that never connects. FlightLive still owns pairing, screen
/// sharing and the input gate; Muse's steps arrive over the gadget link and
/// are dispatched by GhostDispatcher, not by a call.
@MainActor final class GhostCall: PhoneCall {
    let voice: any VoiceInput = SoloAudio()
    var alive: Bool { false }
    var mayRejoin: Bool { false }
    var counters: [String: Int] { [:] }
    var errors: Int { 0 }
    var busyAt: Double { 0 }
    var valid: (() -> Bool)?
    var clear: (() -> Bool)?
    var perform: ((Gesture) async throws -> Bool)?
    var onConnected: (() async throws -> Void)?
    var onAnswer: ((String) -> Void)?
    var onAsk: ((OwnerAsk) async -> Bool)?
    var onAsked: ((OwnerAsk) -> Void)?
    var onStep: ((SessionStep) -> Void)?
    var onFrame: (() -> Void)?
    var onError: ((FlightFault?) -> Void)?
    var onHangup: (() -> Void)?
    var onTrouble: ((String) -> Void)?

    func connect(account: GlideAccount, capture: PhoneCapture, earlier: String?) async throws {
        // No call to connect. The gadget link is the session.
    }
    func resume(after previous: any PhoneCall) {}
    func arm() {}
    func changeView(_ revision: UInt64, after time: Double) {}
    func fence() {}
    func say(_ text: String) -> Bool { false }
    func answer(_ id: UUID, _ yes: Bool) {}
    func close() {}
}
