// MuseGhost: inert PhoneCall stub replacing upstream brains.
// New code for this fork, Apache-2.0.
import Foundation

/// A PhoneCall that never connects. FlightLive still owns pairing, screen
/// sharing and the input gate; Muse's steps arrive over the gadget link
/// (`GhostLink`) and are dispatched by `GhostDispatcher`, not by a call.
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
