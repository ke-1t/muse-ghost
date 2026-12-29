// MuseGhost: on-device Speech recognition for in-app voice input to Muse.
// Uses Apple Speech (ja-JP / en-US per AppLanguage) strictly on-device when supported;
// reuses live ScreenCaptureKit PCM when sharing so AVAudioSession is never disrupted.
// Apache-2.0.

import AVFAudio
import Combine
import Foundation
import Speech

/// Nonisolated PCM conversion and audio-level helpers called from audio capture queues.
private enum GhostSpeechAudio {
    static let livePCMFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 48_000,
        channels: 1,
        interleaved: true
    )!

    static func makeLivePCMBuffer(from data: Data) -> AVAudioPCMBuffer? {
        let frameCount = AVAudioFrameCount(data.count / MemoryLayout<Int16>.size)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: livePCMFormat, frameCapacity: frameCount),
              let dst = buffer.int16ChannelData?[0] else {
            return nil
        }
        buffer.frameLength = frameCount
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            memcpy(dst, base, Int(frameCount) * MemoryLayout<Int16>.size)
        }
        return buffer
    }

    static func pcmLevel(_ data: Data) -> Float {
        let count = data.count / MemoryLayout<Int16>.size
        guard count > 0 else { return 0 }
        let sumSq = data.withUnsafeBytes { raw -> Double in
            let samples = raw.bindMemory(to: Int16.self)
            var total = 0.0
            for sample in samples {
                let norm = Double(sample) / 32768.0
                total += norm * norm
            }
            return total
        }
        let rms = sqrt(sumSq / Double(count))
        return Float(min(1, max(0, rms * 4.5)))
    }

    static func bufferLevel(_ buffer: AVAudioPCMBuffer) -> Float {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        if let channel = buffer.floatChannelData?[0] {
            var sumSq = 0.0
            for i in 0..<count {
                let s = Double(channel[i])
                sumSq += s * s
            }
            return Float(min(1, max(0, sqrt(sumSq / Double(count)) * 4.5)))
        }
        if let channel = buffer.int16ChannelData?[0] {
            var sumSq = 0.0
            for i in 0..<count {
                let s = Double(channel[i]) / 32768.0
                sumSq += s * s
            }
            return Float(min(1, max(0, sqrt(sumSq / Double(count)) * 4.5)))
        }
        return 0
    }
}

@MainActor final class GhostSpeechRecognizer: ObservableObject {
    enum State: Equatable {
        case idle
        case starting
        case listening
        case finishing
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var transcript = ""
    @Published private(set) var level: Float = 0
    @Published private(set) var error: String?

    var isRecording: Bool { state != .idle }

    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var audioEngine: AVAudioEngine?
    private var usingLivePCM = false
    private var detachLivePCM: (() -> Void)?
    private var ownsAudioSession = false
    private var onTranscript: (@MainActor (String) -> Void)?
    private var finishTimer: Task<Void, Never>?
    private var sessionToken = UUID()

    typealias LivePCMAttach = ((@Sendable (Data) -> Void)?) -> Bool

    func clearError() {
        error = nil
    }

    /// Tap-toggle entrypoint: starts on-device recognition when idle,
    /// stops and delivers the finalized transcript when listening.
    func toggle(
        attachLivePCM: LivePCMAttach? = nil,
        onTranscript: @escaping @MainActor (String) -> Void
    ) {
        switch state {
        case .idle:
            start(attachLivePCM: attachLivePCM, onTranscript: onTranscript)
        case .listening:
            stopAndSend()
        case .starting:
            cancel()
        case .finishing:
            break
        }
    }

    func start(
        attachLivePCM: LivePCMAttach? = nil,
        onTranscript: @escaping @MainActor (String) -> Void
    ) {
        guard state == .idle else { return }
        let token = UUID()
        sessionToken = token
        state = .starting
        transcript = ""
        level = 0
        error = nil
        self.onTranscript = onTranscript

        Task { @MainActor [weak self] in
            guard let self, self.sessionToken == token else { return }
            let micGranted = await AVAudioApplication.requestRecordPermission()
            guard self.sessionToken == token else { return }
            guard micGranted else {
                self.fail(GhostL10n.tr("Allow Microphone and Speech Recognition in Settings to use voice input."))
                return
            }

            let speechStatus = await Self.requestSpeechAuthorization()
            guard self.sessionToken == token else { return }
            guard speechStatus == .authorized else {
                self.fail(GhostL10n.tr("Allow Microphone and Speech Recognition in Settings to use voice input."))
                return
            }

            let localeId = AppLanguageStore.shared.selection.speechLocaleIdentifier
            guard let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: localeId)),
                  speechRecognizer.isAvailable else {
                self.fail(GhostL10n.tr("On-device speech recognition isn’t available right now."))
                return
            }
            guard speechRecognizer.supportsOnDeviceRecognition else {
                self.fail(GhostL10n.tr("On-device speech recognition isn’t available for this language."))
                return
            }

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            req.requiresOnDeviceRecognition = true
            if #available(iOS 16.0, *) {
                req.addsPunctuation = true
            }

            self.recognizer = speechRecognizer
            self.request = req

            // Prefer live ScreenCaptureKit PCM when a session is active so we never
            // reconfigure AVAudioSession underneath SCStream.
            if let attachLivePCM {
                let liveAttached = attachLivePCM { [weak req, weak self] pcmData in
                    guard let req, let buffer = GhostSpeechAudio.makeLivePCMBuffer(from: pcmData) else { return }
                    req.append(buffer)
                    let rms = GhostSpeechAudio.pcmLevel(pcmData)
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionToken == token, self.state == .listening else { return }
                        self.level = rms
                    }
                }
                if liveAttached {
                    self.usingLivePCM = true
                    self.detachLivePCM = { _ = attachLivePCM(nil) }
                }
            }

            if !self.usingLivePCM {
                do {
                    try self.startAudioEngine(feeding: req, token: token)
                } catch {
                    self.fail(GhostL10n.tr("Couldn’t start the microphone for voice input."))
                    return
                }
            }

            self.state = .listening
            self.recognitionTask = speechRecognizer.recognitionTask(with: req) { [weak self] result, recError in
                let text = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal ?? false
                let hasError = recError != nil
                Task { @MainActor [weak self] in
                    guard let self, self.sessionToken == token else { return }
                    if let text {
                        self.transcript = text
                    }
                    if isFinal {
                        if self.state == .finishing || self.state == .listening {
                            self.deliverAndCleanup()
                        }
                    } else if hasError {
                        if self.state == .finishing {
                            self.deliverAndCleanup()
                        } else if !self.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.deliverAndCleanup()
                        } else {
                            self.fail(GhostL10n.tr("Couldn’t recognize speech. Try again."))
                        }
                    }
                }
            }
        }
    }

    func stopAndSend() {
        guard state == .listening else { return }
        let token = sessionToken
        state = .finishing
        stopAudioCapture()
        request?.endAudio()

        finishTimer?.cancel()
        finishTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard let self, self.sessionToken == token, self.state == .finishing else { return }
            self.deliverAndCleanup()
        }
    }

    func cancel() {
        sessionToken = UUID()
        finishTimer?.cancel()
        finishTimer = nil
        stopAudioCapture()
        request?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        request = nil
        recognizer = nil
        onTranscript = nil
        transcript = ""
        level = 0
        state = .idle
    }

    // MARK: - Private helpers

    private func deliverAndCleanup() {
        let finalText = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let callback = onTranscript
        sessionToken = UUID()
        finishTimer?.cancel()
        finishTimer = nil
        stopAudioCapture()
        recognitionTask?.cancel()
        recognitionTask = nil
        request = nil
        recognizer = nil
        onTranscript = nil
        transcript = ""
        level = 0
        state = .idle

        if !finalText.isEmpty {
            callback?(finalText)
        }
    }

    private func fail(_ message: String) {
        cancel()
        error = message
    }

    private func startAudioEngine(feeding req: SFSpeechAudioBufferRecognitionRequest, token: UUID) throws {
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(
            .playAndRecord,
            mode: .measurement,
            options: [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP]
        )
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        ownsAudioSession = true

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "GhostSpeech", code: -1)
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak req, weak self] buffer, _ in
            req?.append(buffer)
            let rms = GhostSpeechAudio.bufferLevel(buffer)
            Task { @MainActor [weak self] in
                guard let self, self.sessionToken == token, self.state == .listening else { return }
                self.level = rms
            }
        }
        engine.prepare()
        try engine.start()
        audioEngine = engine
    }

    private func stopAudioCapture() {
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
        if let detach = detachLivePCM {
            detach()
            detachLivePCM = nil
        }
        usingLivePCM = false
        if ownsAudioSession {
            ownsAudioSession = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
    }
}
