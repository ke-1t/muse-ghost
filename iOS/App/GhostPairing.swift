// MuseGhost: Muse Gadget BLE pairing protocol v5, chunk framing, VM selection,
// and device-only Keychain persistence for pairing credentials.
//
// Ported and adapted from notef-neighbor/musedive-iphone
// (Sources/Core/MusePairing.swift, Copyright 2026 notef, Apache-2.0),
// which translated portions from the Muse Gadget SDK
// (linux/src/musegadget/: pairing.py, ble_framing.py, server_hosts.py,
// ble_setup.py, muse_api.py; commit 6a1630e,
// Copyright (c) Meta Platforms, Inc. and affiliates, Apache-2.0).
// Modified for MuseGhost. See NOTICE.

import CryptoKit
import Foundation
import Security

enum GhostMuseConstants {
    static let serviceUUID = "7fdd3d1c-38ea-46cf-8b46-314ecf5f240c"
    static let rxUUID = "4d593029-28a2-4a6e-a1f0-3c2d5e8f9b01"
    static let txUUID = "d75dc4ca-7b2b-4e9c-8f0a-1d2e3f4a5b6c"
    static let defaultAPIBase = "https://api.muse.ai"
    static let defaultNoiseHost = "hatch.metaaivm.com"
    static let allowedAPIURLs: Set<String> = ["https://api.muse.ai", "https://hatch-api.meta.ai"]
    static let allowedNoiseHosts: Set<String> = ["hatch.metaaivm.com"]
    static let advertisedName = "MG-ios"
    static let macAdvertisedName = "MG-mac"
    static let maxNameBytesWith128BitUUID = 8
    static let defaultFirmwareVersion = "1.0.0"
}

enum GhostServerHosts {
    static func apiAllowed(_ url: String?) -> Bool {
        guard let url, !url.isEmpty else { return true }
        return GhostMuseConstants.allowedAPIURLs.contains(url)
    }

    static func noiseAllowed(_ host: String?) -> Bool {
        guard let host, !host.isEmpty else { return true }
        return GhostMuseConstants.allowedNoiseHosts.contains(host)
    }

    static func apiRoot(_ apiURLv2: String?) -> String {
        let chosen = (apiAllowed(apiURLv2) ? apiURLv2 : nil) ?? ""
        let base = chosen.isEmpty ? GhostMuseConstants.defaultAPIBase : chosen
        return base.hasSuffix("/") ? String(base.dropLast()) : base
    }

    static func noiseHost(_ saved: String?) -> String {
        guard let saved, !saved.isEmpty, noiseAllowed(saved) else {
            return GhostMuseConstants.defaultNoiseHost
        }
        return saved
    }
}

// MARK: - Pairing credentials & device-only Keychain storage

struct GhostPairingRecord: Codable, Equatable, Sendable {
    var node_id: String
    var access_token: String
    var refresh_token: String
    var username: String
    var api_url: String
    var api_url_v2: String
    var noise_host: String
    var preferred_vm_id: String
    var sdk_token: String?
    var chat_session_id: String?

    init(
        node_id: String,
        access_token: String,
        refresh_token: String,
        username: String = "",
        api_url: String = "",
        api_url_v2: String = GhostMuseConstants.defaultAPIBase,
        noise_host: String = GhostMuseConstants.defaultNoiseHost,
        preferred_vm_id: String = "",
        sdk_token: String? = nil,
        chat_session_id: String? = nil
    ) {
        self.node_id = node_id
        self.access_token = access_token
        self.refresh_token = refresh_token
        self.username = username
        self.api_url = api_url
        self.api_url_v2 = api_url_v2
        self.noise_host = noise_host
        self.preferred_vm_id = preferred_vm_id
        self.sdk_token = sdk_token
        self.chat_session_id = chat_session_id
    }

    enum CodingKeys: String, CodingKey {
        case node_id, access_token, refresh_token, username, api_url, api_url_v2, noise_host, preferred_vm_id, sdk_token, chat_session_id
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        node_id = try c.decode(String.self, forKey: .node_id)
        access_token = try c.decode(String.self, forKey: .access_token)
        refresh_token = try c.decode(String.self, forKey: .refresh_token)
        username = (try? c.decodeIfPresent(String.self, forKey: .username)) ?? ""
        api_url = (try? c.decodeIfPresent(String.self, forKey: .api_url)) ?? ""
        api_url_v2 = (try? c.decodeIfPresent(String.self, forKey: .api_url_v2)) ?? GhostMuseConstants.defaultAPIBase
        noise_host = (try? c.decodeIfPresent(String.self, forKey: .noise_host)) ?? GhostMuseConstants.defaultNoiseHost
        preferred_vm_id = (try? c.decodeIfPresent(String.self, forKey: .preferred_vm_id)) ?? ""
        sdk_token = try? c.decodeIfPresent(String.self, forKey: .sdk_token)
        chat_session_id = try? c.decodeIfPresent(String.self, forKey: .chat_session_id)
    }

    static func sanitizeChatSessionId(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, raw.count <= 128,
              raw.unicodeScalars.allSatisfy({
                  ($0.value >= 0x41 && $0.value <= 0x5A) ||
                  ($0.value >= 0x61 && $0.value <= 0x7A) ||
                  ($0.value >= 0x30 && $0.value <= 0x39) ||
                  $0 == "-" || $0 == "_" || $0 == "."
              }) else {
            return nil
        }
        return raw
    }

    var isValid: Bool {
        !node_id.isEmpty
            && !access_token.isEmpty
            && !refresh_token.isEmpty
            && GhostServerHosts.apiAllowed(api_url)
            && GhostServerHosts.apiAllowed(api_url_v2)
            && GhostServerHosts.noiseAllowed(noise_host)
    }

    func normalized() -> GhostPairingRecord {
        GhostPairingRecord(
            node_id: node_id,
            access_token: access_token,
            refresh_token: refresh_token,
            username: username,
            api_url: api_url,
            api_url_v2: api_url_v2.isEmpty ? GhostMuseConstants.defaultAPIBase : api_url_v2,
            noise_host: noise_host.isEmpty ? GhostMuseConstants.defaultNoiseHost : noise_host,
            preferred_vm_id: GhostVMSelector.sanitizePreferredVM(preferred_vm_id),
            sdk_token: sdk_token,
            chat_session_id: Self.sanitizeChatSessionId(chat_session_id)
        )
    }

    /// Returns a normalized copy with a dedicated UUID `chat_session_id`,
    /// preserving any already-stored session ID and generating one only once when absent.
    func ensuringChatSessionId(generator: () -> String = { UUID().uuidString.lowercased() }) -> GhostPairingRecord {
        var copy = normalized()
        if copy.chat_session_id == nil {
            copy.chat_session_id = Self.sanitizeChatSessionId(generator()) ?? UUID().uuidString.lowercased()
        }
        return copy
    }

    static func decodeValidatedJSON(_ text: String) -> GhostPairingRecord? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\u{FEFF}") {
            trimmed.removeFirst()
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = trimmed.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(GhostPairingRecord.self, from: data),
              parsed.isValid else {
            return nil
        }
        return parsed.normalized()
    }

    /// Encodes a validated, normalized pairing record as JSON matching the exact
    /// schema accepted by `decodeValidatedJSON(_:)` (iPhone "Import from Mac").
    /// Defaults to compact single-line JSON so pasting into iOS `SecureField`
    /// never truncates on newlines. Omits `chat_session_id` so the receiving
    /// device generates its own dedicated side-chat UUID on Keychain save.
    func encodeExportJSON(prettyPrinted: Bool = false) -> String? {
        guard isValid else { return nil }
        var normalized = self.normalized()
        normalized.chat_session_id = nil
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if prettyPrinted {
            formatting.insert(.prettyPrinted)
        }
        encoder.outputFormatting = formatting
        guard let data = try? encoder.encode(normalized) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Device-only, non-synchronizable Keychain storage for Muse pairing credentials.
/// Matches GhostWireGuardKeys and PairStore accessibility guarantees.
enum GhostPairingStore {
    enum Problem: Error {
        case encode
        case invalidRecord
        case keychain(OSStatus)
    }

    static let defaultService = "jp.studiolouis.museghost.muse"
    private static let account = "pairing"

    private static func baseQuery(service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    static func load(service: String = defaultService) -> GhostPairingRecord? {
        var q = baseQuery(service: service)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let parsed = try? JSONDecoder().decode(GhostPairingRecord.self, from: data),
              parsed.isValid else {
            return nil
        }
        return parsed.normalized()
    }

    static func save(_ record: GhostPairingRecord, service: String = defaultService) throws {
        guard record.isValid else { throw Problem.invalidRecord }
        let normalized = record.normalized()
        guard let data = try? JSONEncoder().encode(normalized) else { throw Problem.encode }
        let query = baseQuery(service: service)
        let fields: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Problem.keychain(status) }
    }

    static func clear(service: String = defaultService) throws {
        let status = SecItemDelete(baseQuery(service: service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Problem.keychain(status)
        }
    }
}

// MARK: - VM selection

struct GhostVM: Equatable, Sendable {
    let vmId: String
    let vmName: String
    let vmURL: String
    let vmAuthToken: String
    let isDefault: Bool
}

enum GhostVMSelector {
    /// Derives the VM session id: `vm_id` if non-empty, else the first host label of `vm_url`
    /// (`wss://<id>.<domain>/`, ASCII letters/digits/hyphens only).
    static func sessionId(for vm: GhostVM) -> String {
        if !vm.vmId.isEmpty { return vm.vmId }
        guard let schemeRange = vm.vmURL.range(of: "://") else { return "" }
        let host = vm.vmURL[schemeRange.upperBound...]
        guard let dot = host.firstIndex(of: ".") else { return "" }
        let label = host[..<dot]
        guard !label.isEmpty,
              label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            return ""
        }
        return String(label)
    }

    static func select(from vms: [GhostVM], preferred: String) -> (vm: GhostVM, sessionId: String)? {
        let valid = vms.compactMap { vm -> (GhostVM, String)? in
            let sid = sessionId(for: vm)
            return sid.isEmpty ? nil : (vm, sid)
        }
        guard !valid.isEmpty else { return nil }
        if !preferred.isEmpty, let matched = valid.first(where: { $0.1 == preferred }) {
            return matched
        }
        if let def = valid.first(where: { $0.0.isDefault }) {
            return def
        }
        return valid.first
    }

    static func sanitizePreferredVM(_ value: Any?) -> String {
        guard let str = value as? String, !str.isEmpty, str.count <= 64,
              str.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }) else {
            return ""
        }
        return str
    }
}

// MARK: - BLE chunk framing

enum GhostBLEFraming {
    static let chunkMagic: UInt8 = 0xFE
    static let headerBytes = 3
    static let maxPacketBytes = 160
    static let maxChunks = 255
    static let maxMessageBytes = 8192

    static func encodeChunks(_ data: Data, mtu: Int = 23) throws -> [Data] {
        let notifyMax = min(mtu > 3 ? mtu - 3 : 20, maxPacketBytes)
        let usable = max(1, notifyMax - headerBytes)
        if data.isEmpty {
            return [Data([chunkMagic, 0, 1])]
        }
        let total = (data.count + usable - 1) / usable
        guard total <= maxChunks else { throw GhostPairingError.status("error_payload_too_large") }
        var packets = [Data]()
        packets.reserveCapacity(total)
        for i in 0..<total {
            let start = data.startIndex + i * usable
            let end = min(start + usable, data.endIndex)
            var pkt = Data([chunkMagic, UInt8(i), UInt8(total)])
            pkt.append(data[start..<end])
            packets.append(pkt)
        }
        return packets
    }
}

final class GhostBLEChunkAssembler {
    private let maxBytes: Int
    private var buf = Data()
    private var total = 0
    private var next = 0

    init(maxBytes: Int = GhostBLEFraming.maxMessageBytes) { self.maxBytes = maxBytes }

    func reset() {
        buf.removeAll(keepingCapacity: true)
        total = 0
        next = 0
    }

    func feed(_ packet: Data) -> Data? {
        guard packet.count >= GhostBLEFraming.headerBytes,
              packet[packet.startIndex] == GhostBLEFraming.chunkMagic else {
            return packet
        }
        let index = Int(packet[packet.startIndex + 1])
        let tot = Int(packet[packet.startIndex + 2])
        let fragment = packet.dropFirst(GhostBLEFraming.headerBytes)
        if tot == 0 { reset(); return nil }
        if index == 0 || tot != total { reset(); total = tot }
        if index != next || index >= total { reset(); return nil }
        if buf.count + fragment.count > maxBytes { reset(); return nil }
        buf.append(fragment)
        next = index + 1
        if next < total { return nil }
        let message = buf
        reset()
        return message
    }
}

// MARK: - Community Pairing v5

enum GhostPairingError: Error, Equatable {
    case status(String)
}

enum GhostBase64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: Any?, maxChars: Int = 4096) throws -> Data {
        guard let s = text as? String, !s.isEmpty, s.count <= maxChars, s.count % 4 != 1,
              s.unicodeScalars.allSatisfy({
                  ($0.value >= 0x41 && $0.value <= 0x5A) ||
                  ($0.value >= 0x61 && $0.value <= 0x7A) ||
                  ($0.value >= 0x30 && $0.value <= 0x39) ||
                  $0 == "-" || $0 == "_"
              }) else {
            throw GhostPairingError.status("error_pairing_invalid_hello")
        }
        var b64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem != 0 { b64 += String(repeating: "=", count: 4 - rem) }
        guard let decoded = Data(base64Encoded: b64) else {
            throw GhostPairingError.status("error_pairing_invalid_hello")
        }
        return decoded
    }
}

final class GhostPairingSession {
    enum State: String { case idle, waitClientFinished, ready, provisioning }

    static let version = 5
    static let model = "hatch_link"
    static let cipherSuite = "p256-hkdf-sha256-aes-gcm-v1"
    static let policyApp = "confirm_app"
    static let policyButton = "confirm_press"
    static let authCommunity = "none"
    static let authOfficial = "fleet_ecdsa_p256_v1"
    static let recordLabel = "hatch-link ble setup v1"
    static let sessionIdLabel = Data("hatch-link session id v1".utf8)

    let nodeId: String
    let deviceId: String
    let mac: String
    let firmwareVersion: String
    let sdkToken: String?
    let pairingPolicy: String

    private var state = State.idle
    private var rxKey: SymmetricKey?
    private var txKey: SymmetricKey?
    private var sessionIdB64 = ""
    private var rxCounter: UInt64 = 0
    private var txCounter: UInt64 = 0
    private var generation = 0

    init(
        nodeId: String,
        deviceId: String,
        mac: String,
        firmwareVersion: String,
        sdkToken: String?,
        pairingPolicy: String = GhostPairingSession.policyApp
    ) {
        self.nodeId = nodeId
        self.deviceId = deviceId
        self.mac = mac
        self.firmwareVersion = firmwareVersion.isEmpty ? "unknown" : firmwareVersion
        self.sdkToken = sdkToken
        self.pairingPolicy = pairingPolicy
    }

    var currentState: State { state }
    var isConfirmed: Bool { state == .ready || state == .provisioning }

    func reset() {
        generation += 1
        state = .idle
        rxKey = nil
        txKey = nil
        sessionIdB64 = ""
        rxCounter = 0
        txCounter = 0
    }

    func deviceInfo(networkReady: Bool = true) -> [String: Any] {
        [
            "type": "device_info",
            "node_id": nodeId,
            "version": firmwareVersion,
            "firmware_version": firmwareVersion,
            "device_id": deviceId,
            "mac": mac,
            "model": Self.model,
            "pairing_protocol": Self.version,
            "pairing_auth": Self.authCommunity,
            "pairing_auth_epoch": 0,
            "pairing_policy": pairingPolicy,
            "build_sha": "",
            "network_ready": networkReady,
        ]
    }

    static func buildTranscript(
        community: Bool,
        authEpoch: Int,
        policy: String,
        deviceId: String,
        nodeId: String,
        mac: String,
        firmwareVersion: String,
        mobilePub: String,
        devicePub: String,
        mobileNonce: String,
        deviceNonce: String
    ) -> String {
        let timeout = policy == policyButton ? 60 : 0
        return [
            "hatch-link-pairing-v\(version)",
            "version=\(version)",
            "initiator_role=mobile",
            "responder_role=link",
            "device_id=\(deviceId)",
            "node_id=\(nodeId)",
            "mac=\(mac)",
            "model=\(model)",
            "firmware_version=\(firmwareVersion)",
            "selected_cipher_suite=\(cipherSuite)",
            "pairing_auth=\(community ? authCommunity : authOfficial)",
            "pairing_auth_epoch=\(authEpoch)",
            "pairing_policy=\(policy)",
            "confirm_timeout_seconds=\(timeout)",
            "mobile_pub=\(mobilePub)",
            "device_pub=\(devicePub)",
            "mobile_nonce=\(mobileNonce)",
            "device_nonce=\(deviceNonce)",
        ].joined(separator: "\n")
    }

    static func deriveSessionKeys(
        ecdhSecret: Data,
        mobileNonce: Data,
        deviceNonce: Data,
        transcriptHash: Data
    ) -> (mobileTx: Data, mobileRx: Data, sessionId: Data) {
        var saltHash = SHA256()
        saltHash.update(data: mobileNonce)
        saltHash.update(data: deviceNonce)
        saltHash.update(data: transcriptHash)
        let salt = Data(saltHash.finalize())

        let sessionSecret = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ecdhSecret),
            salt: salt,
            info: Data(recordLabel.utf8),
            outputByteCount: 32
        )
        let mobileTx = HKDF<SHA256>.expand(
            pseudoRandomKey: sessionSecret,
            info: Data("mobile->device".utf8),
            outputByteCount: 32
        )
        let mobileRx = HKDF<SHA256>.expand(
            pseudoRandomKey: sessionSecret,
            info: Data("device->mobile".utf8),
            outputByteCount: 32
        )
        var sidHash = SHA256()
        sidHash.update(data: sessionIdLabel)
        sidHash.update(data: transcriptHash)
        sidHash.update(data: ecdhSecret)
        let sessionId = Data(sidHash.finalize().prefix(16))

        return (
            mobileTx.withUnsafeBytes { Data($0) },
            mobileRx.withUnsafeBytes { Data($0) },
            sessionId
        )
    }

    static func recordNonce(direction: UInt8, counter: UInt64) -> Data {
        var out = Data([direction, 0, 0, 0])
        var be = counter.bigEndian
        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        return out
    }

    static func recordAAD(sessionIdB64: String, direction: UInt8, counter: UInt64) -> Data {
        let arrow = direction == 0 ? "m2d" : "d2m"
        return Data("\(recordLabel)|\(sessionIdB64)|\(arrow)|\(counter)".utf8)
    }

    func handleHello(
        _ message: [String: Any],
        devicePrivateKey: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey(),
        deviceNonce: Data? = nil
    ) throws -> [String: Any] {
        let verNum = message["version"] as? NSNumber
        let validVer = verNum != nil
            && CFGetTypeID(verNum!) != CFBooleanGetTypeID()
            && verNum!.intValue == Self.version
        guard validVer,
              (message["pairing_auth"] as? String) == Self.authCommunity,
              (message["pairing_policy"] as? String) == pairingPolicy else {
            throw GhostPairingError.status("error_pairing_invalid_hello")
        }
        reset()
        let mobilePubData: Data
        let mobileNonceData: Data
        let peerPub: P256.KeyAgreement.PublicKey
        do {
            mobilePubData = try GhostBase64URL.decode(message["mobile_pub"])
            mobileNonceData = try GhostBase64URL.decode(message["mobile_nonce"])
            guard mobilePubData.count == 65, mobilePubData[mobilePubData.startIndex] == 0x04,
                  mobileNonceData.count == 16 else {
                throw GhostPairingError.status("error_pairing_invalid_hello")
            }
            peerPub = try P256.KeyAgreement.PublicKey(x963Representation: mobilePubData)
        } catch {
            reset()
            throw GhostPairingError.status("error_pairing_invalid_hello")
        }

        let devPubData = devicePrivateKey.publicKey.x963Representation
        let devNonceData = deviceNonce ?? Self.randomBytes(16)
        let transcript = Self.buildTranscript(
            community: true,
            authEpoch: 0,
            policy: pairingPolicy,
            deviceId: deviceId,
            nodeId: nodeId,
            mac: mac,
            firmwareVersion: firmwareVersion,
            mobilePub: GhostBase64URL.encode(mobilePubData),
            devicePub: GhostBase64URL.encode(devPubData),
            mobileNonce: GhostBase64URL.encode(mobileNonceData),
            deviceNonce: GhostBase64URL.encode(devNonceData)
        )
        let transcriptHash = Data(SHA256.hash(data: Data(transcript.utf8)))
        guard let shared = try? devicePrivateKey.sharedSecretFromKeyAgreement(with: peerPub) else {
            reset()
            throw GhostPairingError.status("error_pairing_invalid_hello")
        }
        let ecdhSecret = shared.withUnsafeBytes { Data($0) }
        let keys = Self.deriveSessionKeys(
            ecdhSecret: ecdhSecret,
            mobileNonce: mobileNonceData,
            deviceNonce: devNonceData,
            transcriptHash: transcriptHash
        )
        rxKey = SymmetricKey(data: keys.mobileTx)
        txKey = SymmetricKey(data: keys.mobileRx)
        sessionIdB64 = GhostBase64URL.encode(keys.sessionId)
        rxCounter = 0
        txCounter = 0
        state = .waitClientFinished
        var reply: [String: Any] = [
            "type": "pairing_ready",
            "version": Self.version,
            "device_id": deviceId,
            "node_id": nodeId,
            "mac": mac,
            "model": Self.model,
            "firmware_version": firmwareVersion,
            "pairing_auth": Self.authCommunity,
            "pairing_auth_epoch": 0,
            "pairing_policy": pairingPolicy,
            "device_pub": GhostBase64URL.encode(devPubData),
            "device_nonce": GhostBase64URL.encode(devNonceData),
            "transcript_hash": GhostBase64URL.encode(transcriptHash),
            "session_id": sessionIdB64,
        ]
        if pairingPolicy == Self.policyButton {
            reply["confirm_timeout_seconds"] = 60
        }
        return reply
    }

    func decrypt(_ envelope: [String: Any]) throws -> String {
        guard state != .idle, let rxKey else {
            reset()
            throw GhostPairingError.status("error_pairing_decrypt")
        }
        do {
            guard (envelope["session_id"] as? String) == sessionIdB64,
                  let counterStr = envelope["counter"] as? String,
                  counterStr.allSatisfy(\.isASCII), counterStr.allSatisfy(\.isNumber),
                  let counter = UInt64(counterStr), counter == rxCounter else {
                throw GhostPairingError.status("error_pairing_decrypt")
            }
            let ct = try GhostBase64URL.decode(envelope["ciphertext"], maxChars: 16384)
            let tag = try GhostBase64URL.decode(envelope["tag"])
            guard tag.count == 16 else { throw GhostPairingError.status("error_pairing_decrypt") }
            let nonce = try AES.GCM.Nonce(data: Self.recordNonce(direction: 0, counter: counter))
            let aad = Self.recordAAD(sessionIdB64: sessionIdB64, direction: 0, counter: counter)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
            let plain = try AES.GCM.open(box, using: rxKey, authenticating: aad)
            guard let text = String(data: plain, encoding: .utf8) else {
                throw GhostPairingError.status("error_pairing_decrypt")
            }
            rxCounter += 1
            return text
        } catch {
            reset()
            throw GhostPairingError.status("error_pairing_decrypt")
        }
    }

    func handleClientFinished(_ command: [String: Any]) -> Bool {
        guard command.count == 1,
              (command["action"] as? String) == "pairing_client_finished",
              state == .waitClientFinished,
              rxCounter == 1 else {
            reset()
            return false
        }
        generation += 1
        state = .ready
        return true
    }

    func markProvisioning() -> Bool {
        if state == .ready {
            generation += 1
            state = .provisioning
        }
        return state == .provisioning
    }

    func encryptJSON(_ plaintext: String) -> [String: Any]? {
        guard state != .idle, let txKey else { return nil }
        let counter = txCounter
        guard let nonce = try? AES.GCM.Nonce(data: Self.recordNonce(direction: 1, counter: counter)) else {
            return nil
        }
        let aad = Self.recordAAD(sessionIdB64: sessionIdB64, direction: 1, counter: counter)
        guard let sealed = try? AES.GCM.seal(Data(plaintext.utf8), using: txKey, nonce: nonce, authenticating: aad) else {
            return nil
        }
        txCounter += 1
        return [
            "type": "pairing_encrypted",
            "session_id": sessionIdB64,
            "counter": String(counter),
            "ciphertext": GhostBase64URL.encode(sealed.ciphertext),
            "tag": GhostBase64URL.encode(sealed.tag),
        ]
    }

    func encryptStatus(_ status: String) -> [String: Any]? {
        var msg: [String: Any] = ["type": "status", "status": status]
        if let sdkToken, !sdkToken.isEmpty, status == "pairing_confirmed" {
            msg["sdk_token"] = sdkToken
        }
        guard let data = try? JSONSerialization.data(withJSONObject: msg, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return encryptJSON(text)
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count { bytes[i] = UInt8.random(in: 0...255) }
        return Data(bytes)
    }
}
