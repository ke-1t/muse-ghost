// MuseGhost: iPhone camera QR-code scanner for Muse pairing JSON import.
// Uses VisionKit DataScannerViewController when supported and available, with
// automatic fallback to AVFoundation AVCaptureSession + AVCaptureMetadataOutput.
// Scanned payloads feed the exact same GhostPairingRecord JSON validator and
// Keychain import path as pasted Mac export JSON; credentials are never logged.
// Apache-2.0.

import AVFoundation
import CryptoKit
import SwiftUI
import UIKit
import Vision
#if canImport(VisionKit)
import VisionKit
#endif

struct GhostQRScannerSheet: View {
    let onScannedJSON: @MainActor (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var language = AppLanguageStore.shared

    @State private var state: ScannerState = .checking
    @State private var didComplete = false
    @State private var scanError: String?
    @State private var lastRejectedDigest: Data?
    @State private var lastRejectedAt: Date = .distantPast

    private enum Backend: Equatable {
        #if canImport(VisionKit)
        case dataScanner
        #endif
        case avFoundation
    }

    private enum ScannerState: Equatable {
        case checking
        case requesting
        case scanning(Backend)
        case denied
        case unavailable
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { FlightPalette.ground.ignoresSafeArea() }
                .navigationTitle(GhostL10n.tr("Scan pairing QR code"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(GhostL10n.tr("Cancel"), systemImage: "xmark") { dismiss() }
                            .accessibilityIdentifier("flight.muse.qr.cancel")
                    }
                }
        }
        .foregroundStyle(FlightPalette.ink)
        .tint(FlightPalette.ink)
        .presentationDragIndicator(.visible)
        .task {
            await prepareCamera()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, state == .denied else { return }
            Task { await prepareCamera() }
        }
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .checking, .requesting:
            VStack(spacing: 14) {
                ProgressView()
                Text(verbatim: GhostL10n.tr("Starting camera…"))
                    .font(.subheadline)
                    .foregroundStyle(FlightPalette.detail)
            }
            .padding(24)

        case .scanning(let backend):
            ZStack {
                scannerView(for: backend)
                    .ignoresSafeArea(edges: .bottom)
                if backend == .avFoundation {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.85), lineWidth: 2.5)
                        .frame(width: 240, height: 240)
                        .allowsHitTesting(false)
                }
                VStack {
                    Spacer()
                    VStack(spacing: 8) {
                        if let scanError {
                            Text(verbatim: scanError)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(
                                    FlightPalette.stop.opacity(0.92),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                )
                                .accessibilityIdentifier("flight.muse.qr.error")
                        }
                        Text(verbatim: GhostL10n.tr("Point the camera at a Muse pairing QR code."))
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(FlightPalette.ink.opacity(0.82), in: Capsule())
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 28)
                }
            }

        case .denied:
            VStack(spacing: 18) {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(FlightPalette.detail)
                    .accessibilityHidden(true)
                Text(verbatim: GhostL10n.tr("Camera access is off"))
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(verbatim: GhostL10n.tr("Allow Camera access for MuseGhost in Settings to scan a pairing QR code, or paste the pairing JSON instead."))
                    .font(.subheadline)
                    .foregroundStyle(FlightPalette.detail)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                VStack(spacing: 10) {
                    Button(GhostL10n.tr("Open Settings")) {
                        AppSettings.open()
                    }
                    .buttonStyle(FlightButton())
                    .accessibilityIdentifier("flight.muse.qr.settings")
                    Button(GhostL10n.tr("Paste JSON instead")) {
                        dismiss()
                    }
                    .buttonStyle(FlightButton(.quiet))
                    .accessibilityIdentifier("flight.muse.qr.paste")
                }
                .padding(.top, 6)
            }
            .frame(maxWidth: 420)
            .padding(24)

        case .unavailable:
            VStack(spacing: 18) {
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(FlightPalette.detail)
                    .accessibilityHidden(true)
                Text(verbatim: GhostL10n.tr("Camera unavailable"))
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(verbatim: GhostL10n.tr("This device cannot scan QR codes right now. Paste the pairing JSON instead."))
                    .font(.subheadline)
                    .foregroundStyle(FlightPalette.detail)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                Button(GhostL10n.tr("Paste JSON instead")) {
                    dismiss()
                }
                .buttonStyle(FlightButton())
                .accessibilityIdentifier("flight.muse.qr.paste")
                .padding(.top, 6)
            }
            .frame(maxWidth: 420)
            .padding(24)
        }
    }

    @ViewBuilder private func scannerView(for backend: Backend) -> some View {
        switch backend {
        #if canImport(VisionKit)
        case .dataScanner:
            DataScannerRepresentable(
                isActive: !didComplete,
                onCode: { handleScannedCode($0) },
                onUnavailable: { handleDataScannerUnavailable() }
            )
        #endif
        case .avFoundation:
            AVFoundationQRRepresentable(
                isActive: !didComplete,
                onCode: { handleScannedCode($0) },
                onUnavailable: { handleAVFoundationUnavailable() }
            )
        }
    }

    @MainActor private func prepareCamera() async {
        guard AVCaptureDevice.default(for: .video) != nil else {
            state = .unavailable
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            state = bestBackendState()
        case .notDetermined:
            state = .requesting
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            state = granted ? bestBackendState() : .denied
        case .denied, .restricted:
            state = .denied
        @unknown default:
            state = .unavailable
        }
    }

    @MainActor private func bestBackendState() -> ScannerState {
        #if canImport(VisionKit)
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
            return .scanning(.dataScanner)
        }
        #endif
        return .scanning(.avFoundation)
    }

    @MainActor private func handleDataScannerUnavailable() {
        guard !didComplete else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted:
            state = .denied
        case .authorized:
            if AVCaptureDevice.default(for: .video) != nil {
                state = .scanning(.avFoundation)
            } else {
                state = .unavailable
            }
        default:
            state = .unavailable
        }
    }

    @MainActor private func handleAVFoundationUnavailable() {
        guard !didComplete else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted:
            state = .denied
        default:
            state = .unavailable
        }
    }

    @MainActor private func handleScannedCode(_ payload: String) {
        guard !didComplete else { return }
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        guard GhostPairingRecord.decodeValidatedJSON(trimmed) != nil else {
            let digest = Data(SHA256.hash(data: Data(trimmed.utf8)))
            let now = Date()
            if lastRejectedDigest != digest || now.timeIntervalSince(lastRejectedAt) > 1.5 {
                lastRejectedDigest = digest
                lastRejectedAt = now
                scanError = GhostL10n.tr("That QR code isn’t valid Muse pairing JSON. Point the camera at the pairing QR code.")
            }
            return
        }

        didComplete = true
        scanError = nil
        lastRejectedDigest = nil
        onScannedJSON(trimmed)
    }
}

#if canImport(VisionKit)
private struct DataScannerRepresentable: UIViewControllerRepresentable {
    let isActive: Bool
    let onCode: @MainActor (String) -> Void
    let onUnavailable: @MainActor () -> Void

    func makeUIViewController(context: Context) -> DataScannerHostViewController {
        DataScannerHostViewController(onCode: onCode, onUnavailable: onUnavailable)
    }

    func updateUIViewController(_ uiViewController: DataScannerHostViewController, context: Context) {
        uiViewController.setActive(isActive)
    }
}

private final class DataScannerHostViewController: UIViewController, DataScannerViewControllerDelegate {
    private var scanner: DataScannerViewController?
    private let onCode: @MainActor (String) -> Void
    private let onUnavailable: @MainActor () -> Void
    private var isActive = true
    private var isVisible = false
    private var didNotifyUnavailable = false

    init(
        onCode: @escaping @MainActor (String) -> Void,
        onUnavailable: @escaping @MainActor () -> Void
    ) {
        self.onCode = onCode
        self.onUnavailable = onUnavailable
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        guard DataScannerViewController.isSupported, DataScannerViewController.isAvailable else {
            notifyUnavailable()
            return
        }

        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true
        )
        controller.delegate = self
        addChild(controller)
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controller.view)
        NSLayoutConstraint.activate([
            controller.view.topAnchor.constraint(equalTo: view.topAnchor),
            controller.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            controller.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            controller.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        controller.didMove(toParent: self)
        scanner = controller
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isVisible = true
        if isActive {
            startScanningIfNeeded()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        scanner?.stopScanning()
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if active {
            if isVisible {
                startScanningIfNeeded()
            }
        } else {
            scanner?.stopScanning()
        }
    }

    private func startScanningIfNeeded() {
        guard let scanner else {
            notifyUnavailable()
            return
        }
        guard !scanner.isScanning else { return }
        do {
            try scanner.startScanning()
        } catch {
            notifyUnavailable()
        }
    }

    private func notifyUnavailable() {
        guard !didNotifyUnavailable else { return }
        didNotifyUnavailable = true
        Task { @MainActor [onUnavailable] in
            onUnavailable()
        }
    }

    private func emitBarcode(from item: RecognizedItem) {
        guard isActive else { return }
        if case .barcode(let barcode) = item,
           let payload = barcode.payloadStringValue,
           !payload.isEmpty {
            onCode(payload)
        }
    }

    func dataScanner(
        _ dataScanner: DataScannerViewController,
        didAdd addedItems: [RecognizedItem],
        allItems: [RecognizedItem]
    ) {
        for item in addedItems {
            emitBarcode(from: item)
        }
    }

    func dataScanner(
        _ dataScanner: DataScannerViewController,
        didTapOn item: RecognizedItem
    ) {
        emitBarcode(from: item)
    }

    func dataScanner(
        _ dataScanner: DataScannerViewController,
        becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
    ) {
        notifyUnavailable()
    }
}
#endif

private struct AVFoundationQRRepresentable: UIViewControllerRepresentable {
    let isActive: Bool
    let onCode: @MainActor (String) -> Void
    let onUnavailable: @MainActor () -> Void

    func makeUIViewController(context: Context) -> AVFoundationQRViewController {
        AVFoundationQRViewController(onCode: onCode, onUnavailable: onUnavailable)
    }

    func updateUIViewController(_ uiViewController: AVFoundationQRViewController, context: Context) {
        uiViewController.setActive(isActive)
    }
}

private final class CameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

private final class MetadataDelegateRelay: NSObject, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        for object in metadataObjects {
            if let readable = object as? AVMetadataMachineReadableCodeObject,
               readable.type == .qr,
               let value = readable.stringValue,
               !value.isEmpty {
                onCode?(value)
                return
            }
        }
    }
}

private final class CaptureRunner {
    private let queue = DispatchQueue(label: "jp.studiolouis.museghost.qr-capture")
    let session = AVCaptureSession()

    deinit {
        let session = self.session
        queue.async {
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    func configureAndStart(
        delegate: AVCaptureMetadataOutputObjectsDelegate,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        let session = self.session
        queue.async {
            let ok = Self.configure(session: session, delegate: delegate)
            if ok {
                session.startRunning()
            }
            Task { @MainActor in
                completion(ok)
            }
        }
    }

    func start() {
        let session = self.session
        queue.async {
            if !session.isRunning {
                session.startRunning()
            }
        }
    }

    func stop() {
        let session = self.session
        queue.async {
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    private static func configure(
        session: AVCaptureSession,
        delegate: AVCaptureMetadataOutputObjectsDelegate
    ) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if session.canSetSessionPreset(.high) {
            session.sessionPreset = .high
        }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            return false
        }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            return false
        }
        session.addOutput(output)
        guard output.availableMetadataObjectTypes.contains(.qr) else {
            return false
        }
        output.metadataObjectTypes = [.qr]
        output.setMetadataObjectsDelegate(delegate, queue: .main)
        return true
    }
}

private final class AVFoundationQRViewController: UIViewController {
    private let runner = CaptureRunner()
    private let metadataRelay = MetadataDelegateRelay()
    private let previewView = CameraPreviewView()
    private let onCode: @MainActor (String) -> Void
    private let onUnavailable: @MainActor () -> Void
    private var configured = false
    private var isActive = true
    private var didDisappear = false
    private var didNotifyUnavailable = false

    init(
        onCode: @escaping @MainActor (String) -> Void,
        onUnavailable: @escaping @MainActor () -> Void
    ) {
        self.onCode = onCode
        self.onUnavailable = onUnavailable
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.previewLayer.videoGravity = .resizeAspectFill
        previewView.previewLayer.session = runner.session
        view.addSubview(previewView)
        NSLayoutConstraint.activate([
            previewView.topAnchor.constraint(equalTo: view.topAnchor),
            previewView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            previewView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            previewView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        metadataRelay.onCode = { [weak self] code in
            Task { @MainActor [weak self] in
                guard let self, self.isActive, !self.didDisappear else { return }
                self.onCode(code)
            }
        }
        runner.configureAndStart(delegate: metadataRelay) { [weak self] ok in
            guard let self else { return }
            if ok {
                self.configured = true
                if self.didDisappear || !self.isActive {
                    self.runner.stop()
                }
            } else {
                self.notifyUnavailable()
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        didDisappear = false
        if configured && isActive {
            runner.start()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        didDisappear = true
        runner.stop()
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if active {
            if configured && !didDisappear {
                runner.start()
            }
        } else {
            runner.stop()
        }
    }

    private func notifyUnavailable() {
        guard !didNotifyUnavailable else { return }
        didNotifyUnavailable = true
        Task { @MainActor [onUnavailable] in
            onUnavailable()
        }
    }
}
