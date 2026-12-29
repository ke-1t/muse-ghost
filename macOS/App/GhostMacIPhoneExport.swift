// MuseGhost for Mac: ephemeral iPhone pairing JSON exporter.
// Advertises over BLE with the exact same identity/shape as MuseGhost for iPhone
// ("MG-ios", same setup service/characteristics, Community Pairing v5, and
// ephemeral Noise XX + link.register using GhostLinkProfile.iPhoneExport), then
// yields the validated pairing JSON in memory only without touching Keychain,
// disk, or the Mac app's own pairing record. Apache-2.0.

import Combine
import Foundation

@MainActor private final class RegistrationBox {
    var registered = false
    weak var session: GhostNoiseSession?
}

@MainActor final class GhostIPhonePairingExporter: ObservableObject {
    typealias EphemeralRegistrar = @MainActor (GhostPairingRecord) async -> Bool

    enum Phase: Equatable {
        case idle
        case starting
        case advertising
        case connected
        case registering(nodeId: String)
        case ready(nodeId: String, json: String, registered: Bool)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var showRecoveryHint = false

    let ble: GhostBLEPeripheral

    private let registrar: EphemeralRegistrar?
    private var exportGeneration: UInt64 = 0
    private var registerTask: Task<Void, Never>?
    private var activeSession: GhostNoiseSession?
    private var cancellables = Set<AnyCancellable>()

    private lazy var http: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }()

    init(registrar: EphemeralRegistrar? = nil) {
        self.ble = GhostBLEPeripheral(
            advertisedName: GhostMuseConstants.advertisedName,
            userAgent: GhostLinkProtocol.userAgent
        )
        self.registrar = registrar

        self.ble.onPaired = { [weak self] record in
            guard let self else { return GhostL10n.tr("MuseGhost is closing.") }
            return self.receivePairedRecord(record)
        }

        self.ble.$phase
            .sink { [weak self] blePhase in
                self?.syncBLEPhase(blePhase)
            }
            .store(in: &cancellables)

        self.ble.$showRecoveryHint
            .sink { [weak self] hint in
                self?.showRecoveryHint = hint
            }
            .store(in: &cancellables)
    }

    var advertisedName: String { ble.advertisedName }
    var userAgent: String { ble.userAgent }

    var isRunning: Bool {
        switch phase {
        case .starting, .advertising, .connected, .registering:
            return true
        case .idle, .ready, .failed:
            return false
        }
    }

    /// Exported pairing JSON held strictly in memory (never written to disk or Keychain).
    var exportedJSON: String? {
        if case .ready(_, let json, _) = phase {
            return json
        }
        return nil
    }

    func start(sdkToken raw: String) {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("mgst_"), token.count >= 12 else {
            phase = .failed(GhostL10n.tr("Enter a Muse SDK token starting with mgst_."))
            return
        }
        stop()
        ble.start(sdkToken: token)
    }

    func stop() {
        exportGeneration &+= 1
        registerTask?.cancel()
        registerTask = nil
        activeSession?.close()
        activeSession = nil
        ble.stop()
        showRecoveryHint = false
        phase = .idle
    }

    /// Wipes any in-memory exported JSON and stops any active BLE/Noise handoff.
    func clear() {
        stop()
    }

    /// Awaits completion of any in-flight ephemeral registration task (used by offline tests).
    func waitForPendingExport() async {
        await registerTask?.value
    }

    /// Accepts a validated BLE-provisioned record, encodes the iPhone-compatible
    /// pairing JSON in memory only, and runs a one-shot ephemeral Noise XX +
    /// `link.register` handshake so the Muse app sees the iPhone gadget register.
    @discardableResult
    func receivePairedRecord(_ record: GhostPairingRecord) -> String? {
        exportGeneration &+= 1
        let gen = exportGeneration
        registerTask?.cancel()
        registerTask = nil
        activeSession?.close()
        activeSession = nil
        showRecoveryHint = false

        guard record.isValid,
              let json = record.encodeExportJSON(prettyPrinted: false) else {
            let err = GhostL10n.tr("The pairing record is missing required fields or uses a disallowed host.")
            phase = .failed(err)
            return err
        }

        phase = .registering(nodeId: record.node_id)

        let runRegistrar: EphemeralRegistrar = self.registrar ?? { [weak self] rec in
            guard let self else { return false }
            return await self.registerOnceWithMuse(for: rec)
        }

        registerTask = Task { @MainActor [weak self] in
            let registered = await runRegistrar(record)
            guard let self, !Task.isCancelled, self.exportGeneration == gen else { return }
            self.registerTask = nil
            self.phase = .ready(nodeId: record.node_id, json: json, registered: registered)
        }
        return nil
    }

    private func syncBLEPhase(_ blePhase: GhostBLEPeripheral.Phase) {
        switch blePhase {
        case .idle:
            switch phase {
            case .registering, .ready:
                break
            default:
                phase = .idle
            }
        case .starting:
            phase = .starting
        case .advertising:
            phase = .advertising
        case .connected:
            phase = .connected
        case .paired:
            // Transitioned to .registering / .ready by ble.onPaired.
            break
        case .failed(let message):
            phase = .failed(message)
        }
    }

    /// Performs a one-shot ephemeral Noise XX + `link.register` using the exact
    /// iPhone wire identity (`GhostLinkProfile.iPhoneExport`), then disconnects
    /// immediately so the iPhone app can take over once the JSON is imported.
    private func registerOnceWithMuse(for record: GhostPairingRecord) async -> Bool {
        guard record.isValid else { return false }
        let root = GhostServerHosts.apiRoot(record.api_url_v2)
        guard let url = URL(string: root + "/fetch_vms") else { return false }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(record.access_token)", forHTTPHeaderField: "Authorization")
        req.setValue("1.0.0", forHTTPHeaderField: "X-API-Version")
        req.setValue(GhostLinkProtocol.userAgent, forHTTPHeaderField: "User-Agent")

        let vms: [GhostVM]
        do {
            let (data, resp) = try await http.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
            vms = GhostLinkProtocol.parseVMs(from: data)
        } catch {
            return false
        }

        guard !Task.isCancelled,
              let selected = GhostVMSelector.select(from: vms, preferred: record.preferred_vm_id) else {
            return false
        }

        let box = RegistrationBox()
        let session = GhostNoiseSession(
            noiseHost: GhostServerHosts.noiseHost(record.noise_host),
            vmId: selected.sessionId,
            vmAuthToken: selected.vm.vmAuthToken,
            nodeId: record.node_id,
            profile: .iPhoneExport,
            onRegistered: {
                box.registered = true
                box.session?.close()
            },
            onInvoke: { message in
                guard let id = message["id"] as? String, !id.isEmpty else { return nil }
                return [
                    "method": "link.result",
                    "id": id,
                    "ok": false,
                    "error": "pairing export handoff only; import pairing JSON into MuseGhost on iPhone",
                ]
            }
        )
        box.session = session
        activeSession = session

        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            session.close()
        }
        defer {
            timeoutTask.cancel()
            session.close()
            if activeSession === session {
                activeSession = nil
            }
            box.session = nil
        }

        _ = await session.run()
        return box.registered
    }
}
