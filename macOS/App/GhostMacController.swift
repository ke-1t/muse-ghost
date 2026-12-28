// MuseGhost for Mac: MainActor controller wiring GhostLink, GhostBLEPeripheral,
// GhostMacDispatcher, GhostOwnerPrompt (Safety Gate UI), and TCC permission state.
// Apache-2.0.
import AppKit
import Combine
import Foundation

@MainActor final class GhostMacController: ObservableObject {
    let link: GhostLink
    let ble: GhostBLEPeripheral

    @Published private(set) var screenRecordingGranted = false
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var pendingAsk: OwnerAsk?
    @Published private(set) var lastActivity = "Idle"

    /// Hooked by SwiftUI to open/focus the main window when a Safety Gate prompt arrives.
    var onNeedWindow: (() -> Void)?

    private let ownerPrompt = GhostOwnerPrompt(timeout: 25.0, returnTimeout: 0.0)
    private var previousApp: NSRunningApplication?
    private var lastOCRText = ""
    private var cancellables = Set<AnyCancellable>()
    private var backend: LiveGhostMac?

    init() {
        self.link = GhostLink(profile: .mac)
        self.ble = GhostBLEPeripheral(
            advertisedName: GhostMuseConstants.macAdvertisedName,
            userAgent: GhostMacLinkProfile.userAgent
        )

        let liveBackend = LiveGhostMac(controller: self)
        self.backend = liveBackend
        self.link.attach(handler: GhostMacDispatcher(mac: liveBackend))

        self.ble.onPaired = { [weak self] record in
            guard let self else { return "MuseGhost is closing." }
            let err = self.link.importPairingRecord(record)
            if err == nil {
                self.lastActivity = "Paired over Bluetooth"
                self.link.connect()
            }
            return err
        }

        // Forward nested ObservableObject changes so SwiftUI views stay current.
        link.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        ble.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        refreshPermissions()
    }

    var allPermissionsGranted: Bool {
        screenRecordingGranted && accessibilityGranted
    }

    var menuBarIcon: String {
        if pendingAsk != nil { return "exclamationmark.shield.fill" }
        if link.connected { return "bolt.horizontal.circle.fill" }
        if link.connecting { return "bolt.horizontal.circle" }
        return "desktopcomputer"
    }

    var currentHealth: GhostMacHealth {
        GhostMacHealth(
            paired: link.paired,
            connected: link.connected,
            screenRecordingOK: GhostMacPermissions.hasScreenRecording(),
            accessibilityOK: GhostMacPermissions.hasAccessibility()
        )
    }

    // MARK: - Permissions

    func refreshPermissions() {
        screenRecordingGranted = GhostMacPermissions.hasScreenRecording()
        accessibilityGranted = GhostMacPermissions.hasAccessibility()
    }

    func requestScreenRecording() {
        _ = GhostMacPermissions.requestScreenRecording()
        GhostMacPermissions.openScreenRecordingSettings()
        refreshPermissions()
    }

    func requestAccessibility() {
        _ = GhostMacPermissions.requestAccessibility()
        GhostMacPermissions.openAccessibilitySettings()
        refreshPermissions()
    }

    // MARK: - Connection & pairing

    func connect() {
        ownerPrompt.resetCancellation()
        refreshPermissions()
        link.connect()
        lastActivity = "Connecting to Muse…"
    }

    func disconnect() {
        cancelPendingAsk()
        link.disconnect()
        lastActivity = "Disconnected"
    }

    func unpair() {
        cancelPendingAsk()
        ble.stop()
        link.unpair()
        lastOCRText = ""
        lastActivity = "Unpaired"
    }

    func importPairingJSON(_ jsonText: String) -> String? {
        let err = link.importPairingJSON(jsonText)
        if err == nil {
            ownerPrompt.resetCancellation()
            lastActivity = "Imported pairing"
            link.connect()
        }
        return err
    }

    // MARK: - Safety Gate UI

    func answerPendingAsk(_ allow: Bool) {
        guard let ask = pendingAsk else { return }
        ownerPrompt.answer(ask.id, allow)
        lastActivity = allow ? "Owner allowed gated step" : "Owner denied gated step"
    }

    func cancelPendingAsk() {
        ownerPrompt.cancelAll { [weak self] _ in
            self?.pendingAsk = nil
        }
        previousApp = nil
    }

    fileprivate var isAwaitingOwnerConfirmation: Bool {
        ownerPrompt.isWaiting
    }

    fileprivate var cachedScreenText: String {
        lastOCRText
    }

    fileprivate func updateCachedScreenText(_ text: String) {
        lastOCRText = text
    }

    fileprivate func noteActivity(_ summary: String) {
        lastActivity = summary
    }

    fileprivate func presentOwnerAsk(_ ask: OwnerAsk) async -> Bool {
        let myPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPID {
            previousApp = front
        } else {
            previousApp = nil
        }

        let allowed = await ownerPrompt.ask(
            ask,
            isSessionOpen: { [weak self] in
                guard let self else { return false }
                return self.link.paired && self.link.connected
            },
            isReadyForInput: { true },
            present: { [weak self] request in
                guard let self else { return false }
                self.pendingAsk = request
                self.lastActivity = "Waiting for owner confirmation"
                NSSound.beep()
                self.onNeedWindow?()
                NSApp.activate()
                for window in NSApp.windows where window.canBecomeKey {
                    window.makeKeyAndOrderFront(nil)
                }
                return true
            },
            dismiss: { [weak self] request in
                guard let self else { return }
                if self.pendingAsk?.id == request.id {
                    self.pendingAsk = nil
                }
            }
        )

        if allowed, let targetApp = previousApp, !targetApp.isTerminated {
            _ = targetApp.activate()
            try? await Task.sleep(for: .milliseconds(160))
        }
        previousApp = nil
        return allowed
    }
}

/// Live `GhostMac` implementation connecting `GhostMacDispatcher` to
/// ScreenCaptureKit, Vision OCR, Accessibility, CGEvent input, and the Mac Safety Gate UI.
@MainActor private final class LiveGhostMac: GhostMac {
    private weak var controller: GhostMacController?

    init(controller: GhostMacController) {
        self.controller = controller
    }

    var health: GhostMacHealth {
        guard let controller else {
            return GhostMacHealth(paired: false, connected: false, screenRecordingOK: false, accessibilityOK: false)
        }
        controller.refreshPermissions()
        return controller.currentHealth
    }

    var screenText: String {
        controller?.cachedScreenText ?? ""
    }

    func currentScreenText() async -> String {
        guard let controller else { return "" }
        if GhostMacPermissions.hasScreenRecording(),
           let captured = try? await GhostMacScreenCapture.capture(mode: .ocr),
           let text = captured.text {
            controller.updateCachedScreenText(text)
            return text
        }
        return controller.cachedScreenText
    }

    func captureScreen(mode: GhostScreenMode) async throws -> GhostScreenCapture {
        guard let controller else {
            throw GhostPhoneError("MuseGhost is unavailable")
        }
        controller.refreshPermissions()
        let captured = try await GhostMacScreenCapture.capture(mode: mode)
        if let text = captured.text {
            controller.updateCachedScreenText(text)
        }
        controller.noteActivity("Captured screen (\(mode.rawValue))")
        return captured
    }

    func perform(_ action: GhostMacAction) async throws {
        guard let controller else {
            throw GhostPhoneError("MuseGhost is unavailable")
        }
        controller.refreshPermissions()
        guard !controller.isAwaitingOwnerConfirmation else {
            throw GhostPhoneError("waiting for owner confirmation")
        }
        try await GhostMacInput.perform(action)
        switch action {
        case .click: controller.noteActivity("Delivered mac.click")
        case .type: controller.noteActivity("Delivered mac.type")
        case .key: controller.noteActivity("Delivered mac.key")
        case .open: controller.noteActivity("Delivered mac.open")
        }
    }

    func askOwner(_ ask: OwnerAsk) async -> Bool {
        guard let controller else { return false }
        return await controller.presentOwnerAsk(ask)
    }
}
