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
    static let shared = GhostLink()

    /// True once valid pairing material exists in the Keychain. Never set from
    /// the network; always reflects Keychain state only.
    @Published private(set) var paired = false
    /// True only while a live Noise XX session is registered on /api/gadget/control.
    @Published private(set) var connected = false
    /// True while a connection or reconnection loop is running.
    @Published private(set) var connecting = false
    @Published private(set) var nodeId = ""
    @Published private(set) var status = "Not paired"

    private var record: GhostPairingRecord?
    private var dispatcher: GhostDispatcher
    private var runTask: Task<Void, Never>?
    private var activeSession: GhostNoiseSession?
    private var sessionRegistered = false

    private lazy var http: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }()

    private init() {
        self.dispatcher = GhostDispatcher(phone: UnavailableGhostPhone())
        reloadFromKeychain()
    }

    var active: Bool { runTask != nil }

    /// Installs the phone implementation that `GhostDispatcher` calls.
    /// Every invoke continues to flow through `GhostDispatcher` and `GhostSafetyGate`.
    func attach(phone: (any GhostPhone)?) {
        dispatcher = GhostDispatcher(phone: phone ?? UnavailableGhostPhone())
    }

    // MARK: - Pairing persistence (Keychain only)

    func reloadFromKeychain() {
        if let stored = GhostPairingStore.load() {
            record = stored
            paired = true
            nodeId = stored.node_id
            if !connected && !connecting {
                status = "Paired (not connected)"
            }
        } else {
            if runTask != nil || activeSession != nil {
                disconnect()
            }
            record = nil
            paired = false
            nodeId = ""
            status = "Not paired"
        }
    }

    func importPairingJSON(_ jsonText: String) -> String? {
        guard let parsed = GhostPairingRecord.decodeValidatedJSON(jsonText) else {
            return "The pairing JSON is invalid or uses a disallowed host."
        }
        return importPairingRecord(parsed)
    }

    func importPairingRecord(_ parsed: GhostPairingRecord) -> String? {
        guard parsed.isValid else {
            return "The pairing record is missing required fields or uses a disallowed host."
        }
        do {
            try GhostPairingStore.save(parsed)
        } catch {
            return "Could not save pairing to the Keychain."
        }
        disconnect()
        reloadFromKeychain()
        guard paired else {
            return "Could not verify saved pairing in the Keychain."
        }
        return nil
    }

    func unpair() {
        disconnect()
        try? GhostPairingStore.clear()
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
            status = "Paired (not connected)"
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
                status = "Not paired"
                return
            }

            connecting = true
            status = "Checking Muse VM…"
            let (vms, httpStatus) = await fetchVMs(for: current)
            if Task.isCancelled { break }

            if httpStatus == 401 {
                status = "Refreshing token…"
                if let refreshed = await refreshToken(for: current) {
                    current.access_token = refreshed.accessToken
                    current.refresh_token = refreshed.refreshToken
                    try? GhostPairingStore.save(current)
                    record = GhostPairingStore.load() ?? current
                    continue
                } else {
                    status = "Session expired. Pair again."
                    return
                }
            }

            guard let selected = GhostVMSelector.select(from: vms, preferred: current.preferred_vm_id) else {
                connected = false
                status = "Cannot reach Muse VM (retrying…)"
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, 30)
                continue
            }

            status = "Connecting to Muse…"
            sessionRegistered = false
            let session = GhostNoiseSession(
                noiseHost: GhostServerHosts.noiseHost(current.noise_host),
                vmId: selected.sessionId,
                vmAuthToken: selected.vm.vmAuthToken,
                nodeId: current.node_id,
                onRegistered: { [weak self] in
                    guard let self else { return }
                    self.sessionRegistered = true
                    self.connected = true
                    self.connecting = false
                    self.status = "Connected to Muse"
                },
                onInvoke: { [weak self] message in
                    guard let self else { return nil }
                    return await self.dispatcher.handleMessage(message)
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
                try? GhostPairingStore.clear()
                record = nil
                paired = false
                nodeId = ""
                status = "Muse removed this device"
                return
            case .authRejected:
                connecting = true
                status = "Re-authenticating…"
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, 30)
            case .forbidden:
                connecting = true
                status = "Muse refused connection (retrying…)"
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, 30)
            case .closed(let reason):
                connecting = true
                status = "Disconnected (\(reason)), reconnecting…"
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
        req.setValue(GhostLinkProtocol.userAgent, forHTTPHeaderField: "User-Agent")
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
        req.setValue(GhostLinkProtocol.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await http.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return GhostLinkProtocol.parseRefreshedTokens(from: data)
        } catch {
            return nil
        }
    }
}
