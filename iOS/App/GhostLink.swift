// MuseGhost: Muse Gadget link manager (Keychain pairing persistence, VM discovery,
// token rotation, Noise XX session lifecycle and GhostDispatcher routing).
//
// Ported and adapted from notef-neighbor/musedive-iphone
// (Sources/Device/MuseBridge.swift, Copyright 2026 notef, Apache-2.0),
// which translated portions from the Muse Gadget SDK
// (linux/src/musegadget/muse_api.py and link_client.py, commit 6a1630e,
// Copyright (c) Meta Platforms, Inc. and affiliates, Apache-2.0).
// Modified for MuseGhost. See NOTICE.

import Combine
import Foundation

@MainActor final class GhostLink: ObservableObject {
    #if os(iOS)
    static let shared = GhostLink(profile: .iPhone)
    #else
    static let shared = GhostLink(profile: .unconfigured)
    #endif

    /// True once valid pairing material exists in the Keychain. Never set from
    /// the network; always reflects Keychain state only.
    @Published private(set) var paired = false
    /// True only while a live Noise XX session is registered on /api/gadget/control.
    @Published private(set) var connected = false
    /// True while a connection or reconnection loop is running.
    @Published private(set) var connecting = false
    @Published private(set) var nodeId = ""

    enum StatusKind: Equatable, Sendable {
        case notPaired
        case pairedNotConnected
        case checkingVM
        case refreshingToken
        case sessionExpired
        case cannotReachVM
        case connecting
        case connected
        case removedByMuse
        case reauthenticating
        case refused
        case disconnected(String)

        var localized: String {
            switch self {
            case .notPaired: return GhostL10n.tr("Not paired")
            case .pairedNotConnected: return GhostL10n.tr("Paired (not connected)")
            case .checkingVM: return GhostL10n.tr("Checking Muse VM…")
            case .refreshingToken: return GhostL10n.tr("Refreshing token…")
            case .sessionExpired: return GhostL10n.tr("Session expired. Pair again.")
            case .cannotReachVM: return GhostL10n.tr("Cannot reach Muse VM (retrying…)")
            case .connecting: return GhostL10n.tr("Connecting to Muse…")
            case .connected: return GhostL10n.tr("Connected to Muse")
            case .removedByMuse: return GhostL10n.tr("Muse removed this device")
            case .reauthenticating: return GhostL10n.tr("Re-authenticating…")
            case .refused: return GhostL10n.tr("Muse refused connection (retrying…)")
            case .disconnected(let reason): return GhostL10n.format("Disconnected (%@), reconnecting…", reason)
            }
        }
    }

    struct Persistence {
        let load: (String) -> GhostPairingRecord?
        let save: (GhostPairingRecord, String) throws -> Void
        let clear: (String) throws -> Void

        static let keychain = Persistence(
            load: { service in GhostPairingStore.load(service: service) },
            save: { record, service in try GhostPairingStore.save(record, service: service) },
            clear: { service in try GhostPairingStore.clear(service: service) }
        )
    }

    @Published private(set) var statusKind: StatusKind = .notPaired
    var status: String { statusKind.localized }

    private var profile: GhostLinkProfile
    private let persistence: Persistence
    private var record: GhostPairingRecord?
    private var handler: (any GhostMessageHandler)?
    private var runTask: Task<Void, Never>?
    private var activeSession: GhostNoiseSession?
    private var sessionRegistered = false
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

    init(profile: GhostLinkProfile = .unconfigured, persistence: Persistence = .keychain) {
        self.profile = profile
        self.persistence = persistence
        reloadFromKeychain()
        NotificationCenter.default.publisher(for: AppLanguageStore.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    var active: Bool { runTask != nil }

    /// Updates the link profile (display name, commands_v2, Keychain service).
    func configure(profile: GhostLinkProfile) {
        let serviceChanged = self.profile.keychainService != profile.keychainService
        self.profile = profile
        if serviceChanged {
            reloadFromKeychain()
        }
    }

    /// Installs the command dispatcher that handles inbound `/api/gadget/control` invokes.
    /// Every invoke continues to flow through the dispatcher and `GhostSafetyGate`.
    func attach(handler: (any GhostMessageHandler)?) {
        self.handler = handler
    }

    // MARK: - Pairing persistence (Keychain only)

    func reloadFromKeychain() {
        if let stored = persistence.load(profile.keychainService) {
            record = stored
            paired = true
            nodeId = stored.node_id
            if !connected && !connecting {
                statusKind = .pairedNotConnected
            }
        } else {
            if runTask != nil || activeSession != nil {
                disconnect()
            }
            record = nil
            paired = false
            nodeId = ""
            statusKind = .notPaired
        }
    }

    func importPairingJSON(_ jsonText: String) -> String? {
        guard let parsed = GhostPairingRecord.decodeValidatedJSON(jsonText) else {
            return GhostL10n.tr("The pairing JSON is invalid or uses a disallowed host.")
        }
        return importPairingRecord(parsed)
    }

    func importPairingRecord(_ parsed: GhostPairingRecord) -> String? {
        guard parsed.isValid else {
            return GhostL10n.tr("The pairing record is missing required fields or uses a disallowed host.")
        }
        do {
            try persistence.save(parsed, profile.keychainService)
        } catch {
            return GhostL10n.tr("Could not save pairing to the Keychain.")
        }
        disconnect()
        reloadFromKeychain()
        guard paired else {
            return GhostL10n.tr("Could not verify saved pairing in the Keychain.")
        }
        return nil
    }

    func unpair() {
        disconnect()
        try? persistence.clear(profile.keychainService)
        reloadFromKeychain()
    }

    // MARK: - Session lifecycle

    func connect() {
        if record == nil { reloadFromKeychain() }
        guard paired, record != nil, runTask == nil else { return }
        connecting = true
        runTask = Task { [weak self] in
            await self?.connectionLoop()
        }
    }

    func disconnect() {
        runTask?.cancel()
        runTask = nil
        activeSession?.close()
        activeSession = nil
        connected = false
        connecting = false
        if paired {
            statusKind = .pairedNotConnected
        }
    }

    private func connectionLoop() async {
        var backoff: Double = 2
        defer {
            activeSession = nil
            connected = false
            connecting = false
            runTask = nil
        }

        while !Task.isCancelled {
            guard var current = record, paired else {
                statusKind = .notPaired
                return
            }

            connecting = true
            statusKind = .checkingVM
            let (vms, httpStatus) = await fetchVMs(for: current)
            if Task.isCancelled { break }

            if httpStatus == 401 {
                statusKind = .refreshingToken
                if let refreshed = await refreshToken(for: current) {
                    current.access_token = refreshed.accessToken
                    current.refresh_token = refreshed.refreshToken
                    try? persistence.save(current, profile.keychainService)
                    record = persistence.load(profile.keychainService) ?? current
                    continue
                } else {
                    statusKind = .sessionExpired
                    return
                }
            }

            guard let selected = GhostVMSelector.select(from: vms, preferred: current.preferred_vm_id) else {
                connected = false
                statusKind = .cannotReachVM
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, 30)
                continue
            }

            statusKind = .connecting
            sessionRegistered = false
            let session = GhostNoiseSession(
                noiseHost: GhostServerHosts.noiseHost(current.noise_host),
                vmId: selected.sessionId,
                vmAuthToken: selected.vm.vmAuthToken,
                nodeId: current.node_id,
                profile: profile,
                onRegistered: { [weak self] in
                    guard let self else { return }
                    self.sessionRegistered = true
                    self.connected = true
                    self.connecting = false
                    self.statusKind = .connected
                },
                onInvoke: { [weak self] message in
                    guard let self else { return nil }
                    if let handler = self.handler {
                        return await handler.handleMessage(message)
                    }
                    guard let id = message["id"] as? String, !id.isEmpty else { return nil }
                    return [
                        "method": "link.result",
                        "id": id,
                        "ok": false,
                        "error": "device handler unavailable",
                    ]
                }
            )
            activeSession = session
            let outcome = await session.run()
            activeSession = nil
            connected = false
            if sessionRegistered { backoff = 2 }
            if Task.isCancelled { break }

            switch outcome {
            case .unpaired:
                try? persistence.clear(profile.keychainService)
                record = nil
                paired = false
                nodeId = ""
                statusKind = .removedByMuse
                return
            case .authRejected:
                connecting = true
                statusKind = .reauthenticating
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, 30)
            case .forbidden:
                connecting = true
                statusKind = .refused
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, 30)
            case .closed(let reason):
                connecting = true
                statusKind = .disconnected(reason)
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, 30)
            }
        }
    }

    // MARK: - Muse REST API

    private func fetchVMs(for rec: GhostPairingRecord) async -> ([GhostVM], Int?) {
        let root = GhostServerHosts.apiRoot(rec.api_url_v2)
        guard let url = URL(string: root + "/fetch_vms") else { return ([], nil) }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(rec.access_token)", forHTTPHeaderField: "Authorization")
        req.setValue("1.0.0", forHTTPHeaderField: "X-API-Version")
        req.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await http.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode
            guard code == 200 else { return ([], code) }
            return (GhostLinkProtocol.parseVMs(from: data), code)
        } catch {
            return ([], nil)
        }
    }

    private func refreshToken(for rec: GhostPairingRecord) async -> (accessToken: String, refreshToken: String)? {
        let root = GhostServerHosts.apiRoot(rec.api_url_v2)
        guard let url = URL(string: root + "/device_token/refresh") else { return nil }
        let rawRefresh = rec.refresh_token.split(separator: ":").last.map(String.init) ?? rec.refresh_token
        var body: [String: Any] = ["device_id": rec.node_id]
        if let token = rec.sdk_token, !token.isEmpty { body["sdk_token"] = token }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.setValue("Bearer hatch_refresh:\(rawRefresh)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await http.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return GhostLinkProtocol.parseRefreshedTokens(from: data)
        } catch {
            return nil
        }
    }
}

#if os(iOS)
extension GhostLink {
    /// Installs the phone implementation that `GhostDispatcher` calls.
    /// Every invoke continues to flow through `GhostDispatcher` and `GhostSafetyGate`.
    func attach(phone: (any GhostPhone)?) {
        configure(profile: .iPhone)
        attach(handler: GhostDispatcher(phone: phone ?? UnavailableGhostPhone()))
    }
}
#endif
