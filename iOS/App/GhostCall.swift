// MuseGhost: live PhoneCall + GhostPhone bridge backed by FlightLive's
// existing session, ScreenCaptureKit capture, OwnerAsk UI, input gate,
// iOS ControlNames, and upstream PhoneMind (Sico-GUI 4B) on-device executor.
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
    private var speechListener: (@Sendable (Data) -> Void)?

    var enabled: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue && !stopped } }
    }

    func setSpeechListener(_ listener: (@Sendable (Data) -> Void)?) {
        lock.withLock { speechListener = listener }
    }

    func stop() {
        lock.withLock {
            on = false
            stopped = true
            speechListener = nil
        }
    }

    var deliveredFrames: UInt { lock.withLock { delivered } }
    var droppedFrames: UInt { lock.withLock { dropped } }

    func pushPCM(_ pcm: Data) {
        let listener = lock.withLock { () -> (@Sendable (Data) -> Void)? in
            guard on, !stopped else { return nil }
            delivered += UInt(pcm.count / 2)
            return speechListener
        }
        listener?(pcm)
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
    var controls: (() async -> ControlNames?)?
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
    private var cachedScreen: (frameAt: Double, text: String, controls: [GhostControlItem]) = (0, "", [])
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
        cachedScreen = (0, "", [])
    }

    func fence() {
        cachedScreen = (0, "", [])
    }

    func attachSpeechPCM(_ listener: (@Sendable (Data) -> Void)?) {
        microphone.setSpeechListener(listener)
    }

    func say(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, GhostLink.shared.paired else { return false }
        touchActivity()
        Task { @MainActor in
            await GhostLink.shared.sendChat(trimmed)
        }
        return true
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
        cachedScreen = (0, "", [])
        ownerPrompt.cancelAll { [weak self] ask in
            self?.onAsked?(ask)
        }
        let cont = endContinuation
        endContinuation = nil
        cont?.resume()
    }

    fileprivate func touchActivity() {
        lastActivity = ProcessInfo.processInfo.systemUptime
    }

    fileprivate func currentFrame() -> CGImage? {
        guard active, !closed, valid?() == true, tunnelOK?() == true,
              let capture, let image = capture.latestFrame,
              ScreenFrame.hasContrast(image) else {
            return nil
        }
        return image
    }

    // MARK: - GhostPhone operations

    var screenText: String { cachedScreen.text }

    func currentScreenText() async -> String {
        guard let (text, _) = await readOCRAndControls() else {
            return cachedScreen.text
        }
        return text
    }

    func captureScreen(mode: GhostScreenMode) async -> GhostScreenCapture? {
        guard active, !closed, valid?() == true, tunnelOK?() == true,
              let capture, let image = capture.latestFrame,
              ScreenFrame.hasContrast(image) else {
            return nil
        }
        touchActivity()
        counters["screen", default: 0] += 1

        switch mode {
        case .ocr:
            let (text, controlItems) = await ocrAndControls(for: image, frameAt: capture.lastFrameAt)
            return GhostScreenCapture(mode: .ocr, text: text, controls: controlItems, jpeg: nil)
        case .image:
            let budget = GhostScreen.jpegByteBudget(ocrText: "")
            let jpeg = await Task.detached(priority: .userInitiated) {
                GhostScreen.encodeJPEG(image, maxBytes: budget)
            }.value
            guard let jpeg else { return nil }
            return GhostScreenCapture(mode: .image, text: nil, controls: [], jpeg: jpeg)
        case .both:
            let (text, controlItems) = await ocrAndControls(for: image, frameAt: capture.lastFrameAt)
            let budget = GhostScreen.jpegByteBudget(ocrText: text, controls: controlItems)
            let jpeg = await Task.detached(priority: .userInitiated) {
                GhostScreen.encodeJPEG(image, maxBytes: budget)
            }.value
            guard let jpeg else { return nil }
            return GhostScreenCapture(mode: .both, text: text, controls: controlItems, jpeg: jpeg)
        }
    }

    func captureScreenJPEG() async -> Data? {
        await captureScreen(mode: .both)?.jpeg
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
        touchActivity()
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
        touchActivity()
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
        touchActivity()
        return allowed
    }

    func runTask(
        _ request: GhostTaskRequest,
        healthProvider: @escaping @MainActor () -> GhostHealth
    ) async -> GhostTaskResult {
        touchActivity()
        counters["task", default: 0] += 1
        let env = GhostCallTaskEnvironment(call: self, healthProvider: healthProvider)
        let executor = GhostTaskExecutor(environment: env)
        let result = await executor.run(request)
        touchActivity()
        return result
    }

    static func localModelStatus() -> GhostLocalModelStatus {
        let mind = PhoneMind.shared
        if mind.mending != nil || mind.again != nil {
            return .repairing
        }
        switch mind.state {
        case .missing:
            #if canImport(DiveMind)
            return .unsupported("requires an iPhone with 8 GB RAM")
            #else
            return .unsupported("DiveMind is not included in this build")
            #endif
        case .waiting:
            return PhoneMind.here ? .notPrepared : .notDownloaded
        case .downloading(let bytes):
            let total = max(1, Int64(MindDownload.bytes))
            let pct = Int(min(100, max(0, (bytes * 100) / total)))
            return .downloading(percent: pct)
        case .preparing(_, let part):
            return .preparing(part: part)
        case .ready:
            if mind.jammed {
                return .failed("iOS could not open the prepared model; restart or set it up again")
            }
            return .ready
        case .failed(let why):
            return .failed(why)
        }
    }

    // MARK: - Private OCR & ControlNames helpers

    private func readOCRAndControls() async -> (String, [GhostControlItem])? {
        guard active, !closed, valid?() == true, tunnelOK?() == true,
              let capture, let image = capture.latestFrame,
              ScreenFrame.hasContrast(image) else {
            return nil
        }
        return await ocrAndControls(for: image, frameAt: capture.lastFrameAt)
    }

    private func fetchControls() async -> ControlNames? {
        guard let controls else { return nil }
        return await controls()
    }

    private func ocrAndControls(for image: CGImage, frameAt: Double) async -> (String, [GhostControlItem]) {
        if frameAt > 0, cachedScreen.frameAt == frameAt {
            return (cachedScreen.text, cachedScreen.controls)
        }
        let upright = image.height >= image.width
        async let ocrRead = Self.recognizeRead(in: image)
        async let rawControls = fetchControls()
        let read = await ocrRead
        let controlItems = GhostScreen.controlItems(from: await rawControls, upright: upright)
        let text = GhostScreen.formatOCR(read, controls: controlItems)
        if active, !closed {
            cachedScreen = (frameAt, text, controlItems)
        }
        return (text, controlItems)
    }

    private static func recognizeRead(in image: CGImage) async -> ScreenRead {
        await Task.detached(priority: .userInitiated) {
            (try? await ScreenRead.of(image)) ?? ScreenRead([], nil)
        }.value
    }
}

/// Wires `GhostTaskExecutor` directly to the live `GhostCall` and upstream
/// `PhoneMind.shared` (Sico-GUI 4B) without rewriting the model runner.
@MainActor private final class GhostCallTaskEnvironment: GhostTaskEnvironment {
    private weak var call: GhostCall?
    private let healthProvider: @MainActor () -> GhostHealth

    init(call: GhostCall, healthProvider: @escaping @MainActor () -> GhostHealth) {
        self.call = call
        self.healthProvider = healthProvider
    }

    var health: GhostHealth { healthProvider() }
    var modelStatus: GhostLocalModelStatus { GhostCall.localModelStatus() }
    var thinksAlways: Bool { PhoneMind.shared.thinks }
    var typingLayout: TypingLayout { TypingLayout.current }

    func currentScreenText() async -> String {
        guard let call else { return "" }
        return await call.currentScreenText()
    }

    func currentControls() async -> ControlNames? {
        guard let call, let image = call.currentFrame(), let fetch = call.controls else { return nil }
        guard let names = await fetch(), names.ok else { return nil }
        let upright = image.height >= image.width
        if let controlsUpright = names.upright, controlsUpright != upright { return nil }
        return names
    }

    func captureFinalScreen() async -> GhostScreenCapture? {
        guard let call else { return nil }
        return await call.captureScreen(mode: .ocr)
    }

    func askLocalModel(prompt: String, thinking: Bool) async throws -> String {
        guard let call, let image = call.currentFrame() else {
            throw GhostPhoneError("screen unavailable")
        }
        call.touchActivity()
        let answer = try await PhoneMind.shared.ask(image, prompt, thinking: thinking)
        call.touchActivity()
        return answer.text
    }

    func chooseLocalControl(list: MindList, trail: String, again: Bool) async throws -> GhostLocalChoice? {
        guard PhoneMind.shared.awake, let call else { return nil }
        call.touchActivity()
        let result = try await PhoneMind.shared.choose(list, trail, again: again)
        call.touchActivity()
        return GhostLocalChoice(pick: result.pick, taps: result.taps, done: result.done)
    }

    func perform(_ gesture: Gesture) async throws -> Bool {
        guard let call else {
            throw GhostPhoneError("MuseGhost is not waiting for commands")
        }
        return try await call.performGesture(gesture)
    }

    func askOwner(_ ask: OwnerAsk) async -> Bool {
        guard let call else { return false }
        return await call.askOwner(ask)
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
            waiting: live?.ghostWaiting == true,
            localModelReady: GhostCall.localModelStatus().isReady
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

    func captureScreen(mode: GhostScreenMode) async -> GhostScreenCapture? {
        guard let call = live?.activeGhostCall else { return nil }
        return await call.captureScreen(mode: mode)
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

    func runTask(_ request: GhostTaskRequest) async -> GhostTaskResult {
        guard let call = live?.activeGhostCall else {
            return GhostTaskResult.refused(
                outcome: .unavailable,
                error: health.refusalReason ?? "MuseGhost is not waiting for commands",
                maxSteps: request.maxSteps
            )
        }
        return await call.runTask(request) { [weak self] in
            self?.health ?? GhostHealth(paired: false, connected: false, tunnelOK: false, waiting: false)
        }
    }
}
