// MuseGhost: live PhoneCall + GhostPhone bridge backed by FlightLive's
// existing session, ScreenCaptureKit capture, OwnerAsk UI and input gate.
// New code for this fork, Apache-2.0.
import CoreGraphics
import Foundation

/// Counts delivered microphone frames from ScreenCaptureKit once armed so
/// FlightLive's media-liveness checks stay healthy without WebRTC or audio upload.
final class GhostVoice: VoiceInput, @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    private var stopped = false
    private var delivered: UInt = 0
    private var dropped: UInt = 0

    var enabled: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue && !stopped } }
    }

    func stop() {
        lock.withLock {
            on = false
            stopped = true
        }
    }

    var deliveredFrames: UInt { lock.withLock { delivered } }
    var droppedFrames: UInt { lock.withLock { dropped } }

    func pushPCM(_ pcm: Data) {
        lock.withLock {
            guard on, !stopped else { return }
            delivered += UInt(pcm.count / 2)
        }
    }
}

/// PhoneCall implementation for MuseGhost. FlightLive owns the loopback tunnel,
/// developer services driver, screen capture, foreground checks, OwnerAsk UI,
/// and input gate; GhostCall exposes those capabilities to `FlightGhostPhone`
/// so `GhostDispatcher` reuses the single existing input path.
@MainActor final class GhostCall: PhoneCall {
    private let microphone = GhostVoice()
    var voice: any VoiceInput { microphone }
    var alive: Bool { active && !closed && valid?() == true && tunnelOK?() == true }
    var mayRejoin: Bool { false }
    private(set) var counters = [String: Int]()
    private(set) var errors = 0
    var busyAt: Double { lastActivity }

    var valid: (() -> Bool)?
    var clear: (() -> Bool)?
    var tunnelOK: (() -> Bool)?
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

    private let ownerPrompt = GhostOwnerPrompt()
    private var active = false
    private var closed = false
    private var capture: PhoneCapture?
    private var lastActivity = 0.0
    private var cachedOCR: (frameAt: Double, text: String) = (0, "")
    private var endContinuation: CheckedContinuation<Void, Never>?

    func connect(account: GlideAccount, capture: PhoneCapture, earlier: String?) async throws {
        _ = account
        _ = earlier
        guard !closed else { return }
        self.capture = capture
        active = true
        lastActivity = ProcessInfo.processInfo.systemUptime
        capture.watch { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.active, !self.closed else { return }
                self.onFrame?()
            }
        }
        do {
            try await onConnected?()
        } catch {
            close()
            throw error
        }
        if GhostLink.shared.paired && !GhostLink.shared.active {
            GhostLink.shared.connect()
        }
        guard active, !closed, !Task.isCancelled else {
            close()
            return
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if self.closed || !self.active {
                    cont.resume()
                } else {
                    self.endContinuation = cont
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.close()
            }
        }
    }

    func resume(after previous: any PhoneCall) { _ = previous }

    func arm() {
        guard active, !closed else { return }
        microphone.enabled = true
        if capture?.latestFrame != nil {
            onFrame?()
        }
    }

    func changeView(_ revision: UInt64, after time: Double) {
        _ = revision
        _ = time
        cachedOCR = (0, "")
    }

    func fence() {
        cachedOCR = (0, "")
    }

    func say(_ text: String) -> Bool {
        _ = text
        return false
    }

    func answer(_ id: UUID, _ yes: Bool) {
        ownerPrompt.answer(id, yes)
        lastActivity = ProcessInfo.processInfo.systemUptime
    }

    func close() {
        guard !closed else { return }
        closed = true
        active = false
        microphone.stop()
        capture = nil
        cachedOCR = (0, "")
        ownerPrompt.cancelAll { [weak self] ask in
            self?.onAsked?(ask)
        }
        let cont = endContinuation
        endContinuation = nil
        cont?.resume()
    }

    // MARK: - GhostPhone operations

    var screenText: String { cachedOCR.text }

    func currentScreenText() async -> String {
        guard active, !closed, valid?() == true, tunnelOK?() == true,
              let capture, let image = capture.latestFrame,
              ScreenFrame.hasContrast(image) else {
            return cachedOCR.text
        }
        let frameAt = capture.lastFrameAt
        if frameAt > 0, cachedOCR.frameAt == frameAt {
            return cachedOCR.text
        }
        let text = await Self.recognizeText(in: image)
        if active, !closed {
            cachedOCR = (frameAt, text)
        }
        return text
    }

    func captureScreenJPEG() async -> Data? {
        guard active, !closed, valid?() == true, tunnelOK?() == true,
              let capture, let image = capture.latestFrame,
              ScreenFrame.hasContrast(image) else {
            return nil
        }
        lastActivity = ProcessInfo.processInfo.systemUptime
        counters["screen", default: 0] += 1
        let frameAt = capture.lastFrameAt
        let text: String
        if frameAt > 0, cachedOCR.frameAt == frameAt {
            text = cachedOCR.text
        } else {
            text = await Self.recognizeText(in: image)
            if active, !closed {
                cachedOCR = (frameAt, text)
            }
        }
        let budget = GhostScreen.jpegByteBudget(ocrText: text)
        return await Task.detached(priority: .userInitiated) {
            GhostScreen.encodeJPEG(image, maxBytes: budget)
        }.value
    }

    func performGesture(_ gesture: Gesture) async throws -> Bool {
        guard active, !closed else {
            throw GhostPhoneError("MuseGhost is not waiting for commands")
        }
        guard tunnelOK?() == true else {
            throw GhostPhoneError("loopback tunnel is not connected")
        }
        guard !ownerPrompt.isWaiting else {
            throw GhostPhoneError("waiting for owner confirmation")
        }
        guard valid?() == true else {
            throw GhostPhoneError("screen unavailable")
        }
        lastActivity = ProcessInfo.processInfo.systemUptime
        if !gesture.navigation {
            let limit = ProcessInfo.processInfo.systemUptime + 4
            while active, !closed, !ownerPrompt.isWaiting, clear?() == false,
                  ProcessInfo.processInfo.systemUptime < limit, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        guard active, !closed else {
            throw GhostPhoneError("MuseGhost is not waiting for commands")
        }
        guard tunnelOK?() == true else {
            throw GhostPhoneError("loopback tunnel is not connected")
        }
        guard !ownerPrompt.isWaiting else {
            throw GhostPhoneError("waiting for owner confirmation")
        }
        guard let perform else {
            throw GhostPhoneError("controls unavailable")
        }
        let ok = try await perform(gesture)
        if ok {
            counters["performed", default: 0] += 1
            onStep?(.success)
        } else {
            counters["undelivered", default: 0] += 1
            onStep?(.failed)
        }
        return ok
    }

    func askOwner(_ ask: OwnerAsk) async -> Bool {
        lastActivity = ProcessInfo.processInfo.systemUptime
        let allowed = await ownerPrompt.ask(
            ask,
            isSessionOpen: { self.active && !self.closed && self.tunnelOK?() == true },
            isReadyForInput: { self.valid?() == true },
            present: { request in
                guard let onAsk = self.onAsk else { return false }
                return await onAsk(request)
            },
            dismiss: { request in
                self.onAsked?(request)
            }
        )
        lastActivity = ProcessInfo.processInfo.systemUptime
        return allowed
    }

    private static func recognizeText(in image: CGImage) async -> String {
        await Task.detached(priority: .userInitiated) {
            guard let read = try? await ScreenRead.of(image) else { return "" }
            return GhostScreen.formatOCR(read)
        }.value
    }
}

/// Live `GhostPhone` attached to `GhostLink.shared`, backed by `FlightLive`.
@MainActor final class FlightGhostPhone: GhostPhone {
    private weak var live: FlightLive?
    private let link: GhostLink

    init(live: FlightLive, link: GhostLink = .shared) {
        self.live = live
        self.link = link
    }

    var health: GhostHealth {
        GhostHealth(
            paired: link.paired && PairStore.present,
            connected: link.connected,
            tunnelOK: live?.ghostTunnelOK == true,
            waiting: live?.ghostWaiting == true
        )
    }

    var screenText: String {
        live?.activeGhostCall?.screenText ?? ""
    }

    func currentScreenText() async -> String {
        guard let call = live?.activeGhostCall else { return "" }
        return await call.currentScreenText()
    }

    func screenJPEG() async -> Data? {
        guard let call = live?.activeGhostCall else { return nil }
        return await call.captureScreenJPEG()
    }

    func perform(_ gesture: Gesture) async throws -> Bool {
        guard let call = live?.activeGhostCall else {
            throw GhostPhoneError("MuseGhost is not waiting for commands")
        }
        return try await call.performGesture(gesture)
    }

    func askOwner(_ ask: OwnerAsk) async -> Bool {
        guard let call = live?.activeGhostCall else { return false }
        return await call.askOwner(ask)
    }
}
