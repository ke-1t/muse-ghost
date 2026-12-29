// MuseGhost for Mac: MainActor controller wiring GhostLink, GhostBLEPeripheral,
// GhostMacDispatcher, GhostOwnerPrompt (Safety Gate UI), and TCC permission state.
// Apache-2.0.
import AppKit
import Combine
import Foundation

@MainActor final class GhostMacController: ObservableObject {
    let link: GhostLink
    let ble: GhostBLEPeripheral
    let iphoneExporter: GhostIPhonePairingExporter

    @Published private(set) var screenRecordingGranted = false
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var pendingAsk: OwnerAsk?

    enum ActivityKind: Equatable, Sendable {
        case idle
        case pairedOverBluetooth
        case connectingToMuse
        case disconnected
        case unpaired
        case importedPairing
        case ownerAllowed
        case ownerDenied
        case waitingForConfirmation
        case capturedScreen(String)
        case delivered(String)

        var localized: String {
            switch self {
            case .idle: return GhostL10n.tr("Idle")
            case .pairedOverBluetooth: return GhostL10n.tr("Paired over Bluetooth")
            case .connectingToMuse: return GhostL10n.tr("Connecting to Muse…")
            case .disconnected: return GhostL10n.tr("Disconnected")
            case .unpaired: return GhostL10n.tr("Unpaired")
            case .importedPairing: return GhostL10n.tr("Imported pairing")
            case .ownerAllowed: return GhostL10n.tr("Owner allowed gated step")
            case .ownerDenied: return GhostL10n.tr("Owner denied gated step")
            case .waitingForConfirmation: return GhostL10n.tr("Waiting for owner confirmation")
            case .capturedScreen(let mode): return GhostL10n.format("Captured screen (%@)", mode)
            case .delivered(let cmd): return GhostL10n.format("Delivered %@", cmd)
            }
        }
    }

    @Published private(set) var activityKind: ActivityKind = .idle
    var lastActivity: String { activityKind.localized }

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
        self.iphoneExporter = GhostIPhonePairingExporter()

        let liveBackend = LiveGhostMac(controller: self)
        self.backend = liveBackend
        self.link.attach(handler: GhostMacDispatcher(mac: liveBackend))

        self.ble.onPaired = { [weak self] record in
            guard let self else { return GhostL10n.tr("MuseGhost is closing.") }
            let err = self.link.importPairingRecord(record)
            if err == nil {
                self.activityKind = .pairedOverBluetooth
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
        iphoneExporter.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: AppLanguageStore.didChangeNotification)
            .receive(on: DispatchQueue.main)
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
        activityKind = .connectingToMuse
    }

    func disconnect() {
        cancelPendingAsk()
        link.disconnect(userInitiated: true)
        activityKind = .disconnected
    }

    func setChatForeground(_ active: Bool) {
        link.setChatForeground(active)
    }

    func sendChat(_ text: String) {
        Task {
            await link.sendChat(text)
        }
    }

    func clearChat() {
        link.clearChat()
    }

    func unpair() {
        cancelPendingAsk()
        ble.stop()
        link.unpair()
        lastOCRText = ""
        activityKind = .unpaired
    }

    func importPairingJSON(_ jsonText: String) -> String? {
        let err = link.importPairingJSON(jsonText)
        if err == nil {
            ownerPrompt.resetCancellation()
            activityKind = .importedPairing
            link.connect()
        }
        return err
    }

    func startMacBluetoothPairing(sdkToken: String) {
        iphoneExporter.stop()
        ble.start(sdkToken: sdkToken)
    }

    /// Starts ephemeral iPhone pairing JSON export ("MG-ios"). Stops any active
    /// Mac BLE pairing peripheral to avoid GATT service collision, without ever
    /// disturbing the Mac app's own Keychain pairing record or active Muse link.
    func startIPhoneExport(sdkToken: String) {
        ble.stop()
        iphoneExporter.start(sdkToken: sdkToken)
    }

    func stopIPhoneExport() {
        iphoneExporter.stop()
    }

    func clearIPhoneExport() {
        iphoneExporter.clear()
    }

    // MARK: - Safety Gate UI

    func answerPendingAsk(_ allow: Bool) {
        guard let ask = pendingAsk else { return }
        ownerPrompt.answer(ask.id, allow)
        activityKind = allow ? .ownerAllowed : .ownerDenied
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

    fileprivate func noteActivity(_ kind: ActivityKind) {
        activityKind = kind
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
                self.activityKind = .waitingForConfirmation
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
        controller.noteActivity(.capturedScreen(mode.rawValue))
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
        case .click: controller.noteActivity(.delivered("mac.click"))
        case .type: controller.noteActivity(.delivered("mac.type"))
        case .key: controller.noteActivity(.delivered("mac.key"))
        case .open: controller.noteActivity(.delivered("mac.open"))
        }
    }

    func askOwner(_ ask: OwnerAsk) async -> Bool {
        guard let controller else { return false }
        return await controller.presentOwnerAsk(ask)
    }
}
