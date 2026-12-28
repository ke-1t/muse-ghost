import CryptoKit
import Foundation
import Network
import Security

/// Spec-only BLAKE2s (RFC 7693) and HMAC-BLAKE2s for WireGuard, since
/// CryptoKit provides Curve25519 and ChaCha20-Poly1305 but not BLAKE2s.
enum BLAKE2s {
    private static let iv: [UInt32] = [
        0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
        0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19,
    ]
    private static let sigma: [[Int]] = [
        [ 0,  1,  2,  3,  4,  5,  6,  7,  8,  9, 10, 11, 12, 13, 14, 15],
        [14, 10,  4,  8,  9, 15, 13,  6,  1, 12,  0,  2, 11,  7,  5,  3],
        [11,  8, 12,  0,  5,  2, 15, 13, 10, 14,  3,  6,  7,  1,  9,  4],
        [ 7,  9,  3,  1, 13, 12, 11, 14,  2,  6,  5, 10,  4,  0, 15,  8],
        [ 9,  0,  5,  7,  2,  4, 10, 15, 14,  1, 11, 12,  6,  8,  3, 13],
        [ 2, 12,  6, 10,  0, 11,  8,  3,  4, 13,  7,  5, 15, 14,  1,  9],
        [12,  5,  1, 15, 14, 13,  4, 10,  0,  7,  6,  3,  9,  2,  8, 11],
        [13, 11,  7, 14, 12,  1,  3,  9,  5,  0, 15,  4,  8,  6,  2, 10],
        [ 6, 15, 14,  9, 11,  3,  0,  8, 12,  2, 13,  7,  1,  4, 10,  5],
        [10,  2,  8,  4,  7,  6,  1,  5, 15, 11,  9, 14,  3, 12, 13,  0],
    ]

    static func hash(_ data: Data, key: Data = Data(), digestLength: Int = 32) -> Data {
        precondition((1...32).contains(digestLength) && key.count <= 32)
        var h = iv
        h[0] ^= 0x01010000 ^ (UInt32(key.count) << 8) ^ UInt32(digestLength)
        var t: UInt64 = 0
        var block = [UInt8](repeating: 0, count: 64)
        var used = 0

        if !key.isEmpty {
            for (i, b) in key.enumerated() { block[i] = b }
            used = 64
        }

        let input = [UInt8](data)
        var offset = 0
        while offset < input.count {
            if used == 64 {
                t &+= 64
                compress(&h, block, t, last: false)
                used = 0
            }
            let take = min(64 - used, input.count - offset)
            block.replaceSubrange(used..<(used + take), with: input[offset..<(offset + take)])
            used += take
            offset += take
        }

        t &+= UInt64(used)
        if used < 64 {
            for i in used..<64 { block[i] = 0 }
        }
        compress(&h, block, t, last: true)

        var out = Data(capacity: 32)
        for word in h {
            var le = word.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        return Data(out.prefix(digestLength))
    }

    static func hmac(key: Data, message: Data) -> Data {
        var padded = [UInt8](repeating: 0, count: 64)
        let k = key.count > 64 ? hash(key) : key
        for (i, b) in k.enumerated() { padded[i] = b }
        let ipad = Data(padded.map { $0 ^ 0x36 })
        let opad = Data(padded.map { $0 ^ 0x5C })
        return hash(opad + hash(ipad + message))
    }

    private static func compress(_ h: inout [UInt32], _ block: [UInt8], _ t: UInt64, last: Bool) {
        var m = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 {
            let b = i * 4
            m[i] = UInt32(block[b])
                | (UInt32(block[b + 1]) << 8)
                | (UInt32(block[b + 2]) << 16)
                | (UInt32(block[b + 3]) << 24)
        }
        var v = [UInt32](repeating: 0, count: 16)
        for i in 0..<8 {
            v[i] = h[i]
            v[i + 8] = iv[i]
        }
        v[12] ^= UInt32(truncatingIfNeeded: t)
        v[13] ^= UInt32(truncatingIfNeeded: t >> 32)
        if last { v[14] = ~v[14] }

        for r in 0..<10 {
            let s = sigma[r]
            mix(&v, 0, 4,  8, 12, m[s[0]],  m[s[1]])
            mix(&v, 1, 5,  9, 13, m[s[2]],  m[s[3]])
            mix(&v, 2, 6, 10, 14, m[s[4]],  m[s[5]])
            mix(&v, 3, 7, 11, 15, m[s[6]],  m[s[7]])
            mix(&v, 0, 5, 10, 15, m[s[8]],  m[s[9]])
            mix(&v, 1, 6, 11, 12, m[s[10]], m[s[11]])
            mix(&v, 2, 7,  8, 13, m[s[12]], m[s[13]])
            mix(&v, 3, 4,  9, 14, m[s[14]], m[s[15]])
        }
        for i in 0..<8 { h[i] ^= v[i] ^ v[i + 8] }
    }

    @inline(__always)
    private static func mix(_ v: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt32, _ y: UInt32) {
        v[a] = v[a] &+ v[b] &+ x
        v[d] = rotr(v[d] ^ v[a], 16)
        v[c] = v[c] &+ v[d]
        v[b] = rotr(v[b] ^ v[c], 12)
        v[a] = v[a] &+ v[b] &+ y
        v[d] = rotr(v[d] ^ v[a], 8)
        v[c] = v[c] &+ v[d]
        v[b] = rotr(v[b] ^ v[c], 7)
    }

    @inline(__always)
    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }
}

/// WireGuard responder state machine (Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s,
/// PSK = zeros) that reflects scoped IPv4 loopback packets back to the peer.
struct GhostWireGuardCore {
    static let construction = Data("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8)
    static let identifier = Data("WireGuard v1 zx2c4 Jason@zx2c4.com".utf8)
    static let mac1Label = Data("mac1----".utf8)
    static let initialChainKey = BLAKE2s.hash(construction)
    static let initialHash = BLAKE2s.hash(initialChainKey + identifier)
    static let rejectAfterMessages: UInt64 = UInt64.max - (1 << 13)
    static let rejectAfterTime: TimeInterval = 180
    static let clientAddress: [UInt8] = [10, 7, 0, 2]
    static let peerAddress: [UInt8] = [10, 7, 0, 1]

    /// 2048-bit sliding anti-replay window backed by a 64-word ring so the
    /// leading word never aliases an in-window trailing word.
    struct ReplayWindow {
        static let size: UInt64 = 2048
        private static let words = 64
        private static let mask: UInt64 = 63

        private var next: UInt64 = 0
        private var bitmap = [UInt64](repeating: 0, count: words)

        func canAccept(_ counter: UInt64) -> Bool {
            guard counter < GhostWireGuardCore.rejectAfterMessages else { return false }
            if counter >= next { return true }
            let behind = next - 1 - counter
            guard behind < Self.size else { return false }
            let word = Int((counter >> 6) & Self.mask)
            return (bitmap[word] & (UInt64(1) << (counter & 63))) == 0
        }

        mutating func record(_ counter: UInt64) {
            if counter >= next {
                let newBlock = counter >> 6
                if next > 0 {
                    let oldBlock = (next - 1) >> 6
                    if newBlock > oldBlock {
                        let advance = newBlock - oldBlock
                        if advance >= UInt64(Self.words) {
                            bitmap = [UInt64](repeating: 0, count: Self.words)
                        } else {
                            for b in (oldBlock + 1)...newBlock {
                                bitmap[Int(b & Self.mask)] = 0
                            }
                        }
                    }
                }
                next = counter + 1
            }
            let word = Int((counter >> 6) & Self.mask)
            bitmap[word] |= UInt64(1) << (counter & 63)
        }
    }

    private struct Session {
        let localIndex: UInt32
        let remoteIndex: UInt32
        let receiveKey: SymmetricKey
        let sendKey: SymmetricKey
        let created: Date
        let generation: UInt64
        var sendCounter: UInt64 = 0
        var replay = ReplayWindow()
    }

    let serverKey: Curve25519.KeyAgreement.PrivateKey
    let clientPublicKey: Curve25519.KeyAgreement.PublicKey
    private let serverMac1Key: Data
    private let clientMac1Key: Data
    private var lastTimestamp: Data?
    private var sessions: [UInt32: Session] = [:]
    private var generation: UInt64 = 0
    private(set) var handshakes: Int = 0

    init(serverKey: Curve25519.KeyAgreement.PrivateKey, clientPublicKey: Curve25519.KeyAgreement.PublicKey) {
        self.serverKey = serverKey
        self.clientPublicKey = clientPublicKey
        self.serverMac1Key = BLAKE2s.hash(Self.mac1Label + serverKey.publicKey.rawRepresentation)
        self.clientMac1Key = BLAKE2s.hash(Self.mac1Label + clientPublicKey.rawRepresentation)
    }

    /// Handles one WireGuard UDP datagram (Type 1 handshake initiation or
    /// Type 4 transport data) and returns the reply datagram, if any.
    mutating func process(_ packet: Data, now: Date = Date()) -> Data? {
        guard packet.count >= 4 else { return nil }
        let s = packet.startIndex
        guard packet[s + 1] == 0, packet[s + 2] == 0, packet[s + 3] == 0 else { return nil }
        switch packet[s] {
        case 1: return handleInitiation(packet, now: now)
        case 4: return handleTransport(packet, now: now)
        default: return nil
        }
    }

    private mutating func handleInitiation(_ packet: Data, now: Date) -> Data? {
        guard packet.count == 148 else { return nil }
        let s = packet.startIndex

        // Check mac1 first so unauthenticated traffic never triggers DH.
        let mac1 = BLAKE2s.hash(Data(packet[s..<(s + 116)]), key: serverMac1Key, digestLength: 16)
        guard Self.constantTimeEqual(mac1, Data(packet[(s + 116)..<(s + 132)])) else { return nil }

        let senderIndex = Self.readLE32(packet, at: 4)
        let eInitData = Data(packet[(s + 8)..<(s + 40)])
        let encStatic = Data(packet[(s + 40)..<(s + 88)])
        let encTimestamp = Data(packet[(s + 88)..<(s + 116)])

        do {
            let eInit = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: eInitData)
            var c = Self.initialChainKey
            var h = BLAKE2s.hash(Self.initialHash + serverKey.publicKey.rawRepresentation)

            c = Self.kdf1(key: c, input: eInitData)
            h = BLAKE2s.hash(h + eInitData)

            let (c1, k1) = Self.kdf2(key: c, input: try Self.dh(serverKey, eInit))
            c = c1
            let staticPlain = try Self.aeadOpen(key: SymmetricKey(data: k1), counter: 0, ciphertext: encStatic, aad: h)
            guard staticPlain.count == 32,
                  Self.constantTimeEqual(staticPlain, clientPublicKey.rawRepresentation) else { return nil }
            h = BLAKE2s.hash(h + encStatic)

            let (c2, k2) = Self.kdf2(key: c, input: try Self.dh(serverKey, clientPublicKey))
            c = c2
            let timestamp = try Self.aeadOpen(key: SymmetricKey(data: k2), counter: 0, ciphertext: encTimestamp, aad: h)
            guard timestamp.count == 12 else { return nil }
            if let last = lastTimestamp, !Self.isGreaterTimestamp(timestamp, than: last) { return nil }
            h = BLAKE2s.hash(h + encTimestamp)

            let eResp = Curve25519.KeyAgreement.PrivateKey()
            let eRespPub = eResp.publicKey.rawRepresentation
            c = Self.kdf1(key: c, input: eRespPub)
            h = BLAKE2s.hash(h + eRespPub)
            c = Self.kdf1(key: c, input: try Self.dh(eResp, eInit))
            c = Self.kdf1(key: c, input: try Self.dh(eResp, clientPublicKey))

            let (c3, tau, k3) = Self.kdf3(key: c, input: Data(repeating: 0, count: 32))
            c = c3
            h = BLAKE2s.hash(h + tau)
            let encNothing = try Self.aeadSeal(key: SymmetricKey(data: k3), counter: 0, plaintext: Data(), aad: h)

            // WireGuard section 5.4.5: first key is initiator->responder, second is responder->initiator.
            let (recvKeyData, sendKeyData) = Self.kdf2(key: c, input: Data())
            let localIndex = allocateIndex()

            lastTimestamp = timestamp
            generation &+= 1
            sessions[localIndex] = Session(
                localIndex: localIndex,
                remoteIndex: senderIndex,
                receiveKey: SymmetricKey(data: recvKeyData),
                sendKey: SymmetricKey(data: sendKeyData),
                created: now,
                generation: generation
            )
            pruneSessions(now: now)
            handshakes &+= 1

            var reply = Data(capacity: 92)
            reply.append(contentsOf: [2, 0, 0, 0])
            Self.writeLE32(localIndex, into: &reply)
            Self.writeLE32(senderIndex, into: &reply)
            reply.append(eRespPub)
            reply.append(encNothing)
            reply.append(BLAKE2s.hash(reply, key: clientMac1Key, digestLength: 16))
            reply.append(Data(repeating: 0, count: 16))
            return reply
        } catch {
            return nil
        }
    }

    private mutating func handleTransport(_ packet: Data, now: Date) -> Data? {
        guard packet.count >= 32 else { return nil }
        let receiverIndex = Self.readLE32(packet, at: 4)
        let counter = Self.readLE64(packet, at: 8)

        guard var session = sessions[receiverIndex],
              now.timeIntervalSince(session.created) < Self.rejectAfterTime,
              session.replay.canAccept(counter) else { return nil }

        let s = packet.startIndex
        let ciphertext = Data(packet[(s + 16)...])
        guard let plaintext = try? Self.aeadOpen(key: session.receiveKey, counter: counter, ciphertext: ciphertext, aad: Data()) else {
            return nil
        }
        // Only advance the replay window after authentication succeeds so
        // forged packets cannot shift the window and DoS the session.
        session.replay.record(counter)

        // Empty plaintext is a WireGuard keepalive.
        guard !plaintext.isEmpty else {
            sessions[receiverIndex] = session
            return nil
        }

        guard let reflected = Self.reflectIPv4(plaintext),
              session.sendCounter < Self.rejectAfterMessages else {
            sessions[receiverIndex] = session
            return nil
        }

        let sendCounter = session.sendCounter
        session.sendCounter += 1
        sessions[receiverIndex] = session

        var padded = reflected
        let rem = padded.count % 16
        if rem != 0 { padded.append(Data(repeating: 0, count: 16 - rem)) }

        guard let encrypted = try? Self.aeadSeal(key: session.sendKey, counter: sendCounter, plaintext: padded, aad: Data()) else {
            return nil
        }
        var reply = Data(capacity: 16 + encrypted.count)
        reply.append(contentsOf: [4, 0, 0, 0])
        Self.writeLE32(session.remoteIndex, into: &reply)
        Self.writeLE64(sendCounter, into: &reply)
        reply.append(encrypted)
        return reply
    }

    private func allocateIndex() -> UInt32 {
        while true {
            let candidate = UInt32.random(in: 1...UInt32.max)
            if sessions[candidate] == nil { return candidate }
        }
    }

    private mutating func pruneSessions(now: Date) {
        // Keep current, previous and pending sessions so rekeying overlaps cleanly.
        sessions = sessions.filter { now.timeIntervalSince($0.value.created) < Self.rejectAfterTime }
        while sessions.count > 3, let oldest = sessions.min(by: { $0.value.generation < $1.value.generation })?.key {
            sessions.removeValue(forKey: oldest)
        }
    }

    /// Swaps IPv4 source and destination for packets strictly scoped to
    /// 10.7.0.2 -> 10.7.0.1 and recomputes the IPv4 header checksum.
    /// TCP and UDP checksums stay valid under an address swap because their
    /// IPv4 pseudo-header sums source and destination via commutative 16-bit
    /// one's-complement addition.
    static func reflectIPv4(_ packet: Data) -> Data? {
        guard packet.count >= 20 else { return nil }
        let s = packet.startIndex
        let vihl = packet[s]
        guard (vihl >> 4) == 4 else { return nil }
        let ihl = Int(vihl & 0x0F) * 4
        guard ihl >= 20, ihl <= packet.count else { return nil }
        let totalLength = (Int(packet[s + 2]) << 8) | Int(packet[s + 3])
        guard totalLength >= ihl, totalLength <= packet.count else { return nil }

        var out = [UInt8](packet[s..<(s + totalLength)])
        guard Array(out[12..<16]) == clientAddress, Array(out[16..<20]) == peerAddress else { return nil }

        for i in 0..<4 { out.swapAt(12 + i, 16 + i) }
        let sum = ipv4Checksum(out, length: ihl)
        out[10] = UInt8(sum >> 8)
        out[11] = UInt8(sum & 0xFF)
        return Data(out)
    }

    static func ipv4Checksum(_ bytes: [UInt8], length: Int) -> UInt16 {
        var sum: UInt32 = 0
        for i in stride(from: 0, to: length, by: 2) where i != 10 {
            sum += (UInt32(bytes[i]) << 8) | UInt32(bytes[i + 1])
        }
        while (sum >> 16) != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum & 0xFFFF)
    }

    static func kdf1(key: Data, input: Data) -> Data {
        let t0 = BLAKE2s.hmac(key: key, message: input)
        return BLAKE2s.hmac(key: t0, message: Data([0x01]))
    }

    static func kdf2(key: Data, input: Data) -> (Data, Data) {
        let t0 = BLAKE2s.hmac(key: key, message: input)
        let t1 = BLAKE2s.hmac(key: t0, message: Data([0x01]))
        let t2 = BLAKE2s.hmac(key: t0, message: t1 + Data([0x02]))
        return (t1, t2)
    }

    static func kdf3(key: Data, input: Data) -> (Data, Data, Data) {
        let t0 = BLAKE2s.hmac(key: key, message: input)
        let t1 = BLAKE2s.hmac(key: t0, message: Data([0x01]))
        let t2 = BLAKE2s.hmac(key: t0, message: t1 + Data([0x02]))
        let t3 = BLAKE2s.hmac(key: t0, message: t2 + Data([0x03]))
        return (t1, t2, t3)
    }

    static func dh(_ priv: Curve25519.KeyAgreement.PrivateKey, _ pub: Curve25519.KeyAgreement.PublicKey) throws -> Data {
        let secret = try priv.sharedSecretFromKeyAgreement(with: pub)
        return secret.withUnsafeBytes { Data($0) }
    }

    static func nonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes = Data(repeating: 0, count: 4)
        writeLE64(counter, into: &bytes)
        return try ChaChaPoly.Nonce(data: bytes)
    }

    static func aeadSeal(key: SymmetricKey, counter: UInt64, plaintext: Data, aad: Data) throws -> Data {
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: try nonce(counter), authenticating: aad)
        return box.ciphertext + box.tag
    }

    static func aeadOpen(key: SymmetricKey, counter: UInt64, ciphertext: Data, aad: Data) throws -> Data {
        guard ciphertext.count >= 16 else { throw CryptoKitError.authenticationFailure }
        let split = ciphertext.endIndex - 16
        let box = try ChaChaPoly.SealedBox(
            nonce: try nonce(counter),
            ciphertext: ciphertext[..<split],
            tag: ciphertext[split...]
        )
        return try ChaChaPoly.open(box, using: key, authenticating: aad)
    }

    private static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }

    private static func isGreaterTimestamp(_ a: Data, than b: Data) -> Bool {
        for (x, y) in zip(a, b) where x != y { return x > y }
        return false
    }

    static func readLE32(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return UInt32(data[i])
            | (UInt32(data[i + 1]) << 8)
            | (UInt32(data[i + 2]) << 16)
            | (UInt32(data[i + 3]) << 24)
    }

    static func readLE64(_ data: Data, at offset: Int) -> UInt64 {
        let i = data.startIndex + offset
        var value: UInt64 = 0
        for k in 0..<8 { value |= UInt64(data[i + k]) << (UInt64(k) * 8) }
        return value
    }

    static func writeLE32(_ value: UInt32, into data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    static func writeLE64(_ value: UInt64, into data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

/// Per-install WireGuard keypairs kept in the device-only Keychain.
/// Private keys never leave this iPhone and are never embedded in source.
enum GhostWireGuardKeys {
    enum Problem: Error { case keychain(OSStatus) }
    struct Pair {
        let server: Curve25519.KeyAgreement.PrivateKey
        let client: Curve25519.KeyAgreement.PrivateKey
    }

    private static let service = "jp.studiolouis.museghost.wireguard"

    static func loadOrCreate() throws -> Pair {
        Pair(server: try loadOrCreate(account: "server"), client: try loadOrCreate(account: "client"))
    }

    static func configText(for pair: Pair, port: UInt16 = GhostWireGuard.port) -> String {
        let clientPrivate = pair.client.rawRepresentation.base64EncodedString()
        let serverPublic = pair.server.publicKey.rawRepresentation.base64EncodedString()
        return """
        [Interface]
        PrivateKey = \(clientPrivate)
        Address = 10.7.0.2/32
        MTU = 1280

        [Peer]
        PublicKey = \(serverPublic)
        AllowedIPs = 10.7.0.1/32
        Endpoint = 127.0.0.1:\(port)
        PersistentKeepalive = 25

        """
    }

    private static func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    private static func loadOrCreate(account: String) throws -> Curve25519.KeyAgreement.PrivateKey {
        var read = query(account: account)
        read[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &item)
        if status == errSecSuccess,
           let raw = item as? Data,
           raw.count == 32,
           let existing = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) {
            return existing
        }
        // Only generate on missing/damaged item; never overwrite keys on a locked Keychain error.
        guard status == errSecItemNotFound || status == errSecSuccess else { throw Problem.keychain(status) }

        let fresh = Curve25519.KeyAgreement.PrivateKey()
        let fields: [String: Any] = [
            kSecValueData as String: fresh.rawRepresentation,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let base = query(account: account)
        var save = SecItemUpdate(base as CFDictionary, fields as CFDictionary)
        if save == errSecItemNotFound {
            save = SecItemAdd(base.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard save == errSecSuccess else { throw Problem.keychain(save) }
        return fresh
    }
}

/// Loopback UDP responder on 127.0.0.1:51820 for the official WireGuard app.
final class GhostWireGuard: @unchecked Sendable {
    static let shared = GhostWireGuard()
    static let port: UInt16 = 51820
    static let configFileName = "MuseGhost-Loopback.conf"

    private let queue = DispatchQueue(label: "jp.studiolouis.museghost.wireguard", qos: .userInitiated)
    private var keys: GhostWireGuardKeys.Pair?
    private var core: GhostWireGuardCore?
    private var listener: NWListener?
    private var listenerReady = false
    private var startWaiters: [CheckedContinuation<Void, Error>] = []
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var handshakeWaiters: [UUID: (Int, CheckedContinuation<Bool, Never>)] = [:]

    private init() {}

    /// WireGuard .conf for the official app, using this install's Keychain keys.
    func configText() throws -> String {
        try queue.sync {
            let pair = try ensureKeysLocked()
            return GhostWireGuardKeys.configText(for: pair)
        }
    }

    var handshakeCount: Int {
        queue.sync { core?.handshakes ?? 0 }
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    _ = try ensureCoreLocked()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                if listener != nil {
                    if listenerReady {
                        continuation.resume()
                    } else {
                        startWaiters.append(continuation)
                    }
                    return
                }
                let params = NWParameters.udp
                params.allowLocalEndpointReuse = true
                params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Self.port)!)
                let newListener: NWListener
                do {
                    newListener = try NWListener(using: params)
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                listener = newListener
                listenerReady = false
                startWaiters.append(continuation)
                newListener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        guard self.listener === newListener else { return }
                        self.listenerReady = true
                        self.settleStartWaitersLocked(.success(()))
                    case .failed(let error):
                        if self.listener === newListener {
                            self.listener = nil
                            self.listenerReady = false
                        }
                        self.cancelConnectionsLocked()
                        self.settleStartWaitersLocked(.failure(error))
                    case .cancelled:
                        if self.listener === newListener {
                            self.listener = nil
                            self.listenerReady = false
                        }
                        self.cancelConnectionsLocked()
                        self.settleStartWaitersLocked(.failure(CancellationError()))
                    default:
                        break
                    }
                }
                newListener.newConnectionHandler = { [weak self] connection in
                    self?.acceptLocked(connection)
                }
                newListener.start(queue: queue)
            }
        }
    }

    /// Closes the UDP listener while keeping in-memory session state so
    /// back-to-back checks don't wait on WireGuard's dead-peer timer.
    func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                failWaitersLocked()
                settleStartWaitersLocked(.failure(CancellationError()))
                cancelConnectionsLocked()
                listenerReady = false
                guard let active = listener else {
                    continuation.resume()
                    return
                }
                listener = nil
                var done = false
                func finish() {
                    guard !done else { return }
                    done = true
                    continuation.resume()
                }
                active.stateUpdateHandler = { state in
                    if case .cancelled = state { finish() }
                }
                active.cancel()
                queue.asyncAfter(deadline: .now() + 0.3) { finish() }
            }
        }
    }

    /// Waits for a WireGuard handshake newer than `count`, returning early if
    /// one has already arrived or if the task is cancelled.
    func waitForHandshake(after count: Int, timeout: TimeInterval) async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                queue.async { [self] in
                    if Task.isCancelled {
                        continuation.resume(returning: false)
                        return
                    }
                    if (core?.handshakes ?? 0) > count {
                        continuation.resume(returning: true)
                        return
                    }
                    handshakeWaiters[id] = (count, continuation)
                    queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                        guard let self, let (_, cont) = self.handshakeWaiters.removeValue(forKey: id) else { return }
                        cont.resume(returning: false)
                    }
                }
            }
        } onCancel: {
            queue.async { [weak self] in
                guard let self, let (_, cont) = self.handshakeWaiters.removeValue(forKey: id) else { return }
                cont.resume(returning: false)
            }
        }
    }

    private func ensureKeysLocked() throws -> GhostWireGuardKeys.Pair {
        if let keys { return keys }
        let pair = try GhostWireGuardKeys.loadOrCreate()
        keys = pair
        return pair
    }

    private func ensureCoreLocked() throws -> GhostWireGuardCore {
        if let core { return core }
        let pair = try ensureKeysLocked()
        let created = GhostWireGuardCore(serverKey: pair.server, clientPublicKey: pair.client.publicKey)
        core = created
        return created
    }

    private func acceptLocked(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled:
                self.connections.removeValue(forKey: key)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveLocked(on: connection, key: key)
    }

    private func receiveLocked(on connection: NWConnection, key: ObjectIdentifier) {
        connection.receiveMessage { [weak self] content, _, _, error in
            guard let self else { return }
            if let data = content, !data.isEmpty {
                let before = self.core?.handshakes ?? 0
                let reply = self.core?.process(data)
                let after = self.core?.handshakes ?? 0
                if after > before {
                    self.notifyHandshakeLocked(after)
                }
                if let reply {
                    connection.send(content: reply, completion: .contentProcessed { _ in })
                }
            }
            if error != nil || self.connections[key] == nil {
                self.connections.removeValue(forKey: key)
                return
            }
            self.receiveLocked(on: connection, key: key)
        }
    }

    private func notifyHandshakeLocked(_ count: Int) {
        for (id, entry) in handshakeWaiters where count > entry.0 {
            handshakeWaiters.removeValue(forKey: id)
            entry.1.resume(returning: true)
        }
    }

    private func settleStartWaitersLocked(_ result: Result<Void, Error>) {
        let pending = startWaiters
        startWaiters.removeAll()
        for waiter in pending { waiter.resume(with: result) }
    }

    private func failWaitersLocked() {
        let pending = handshakeWaiters
        handshakeWaiters.removeAll()
        for (_, entry) in pending { entry.1.resume(returning: false) }
    }

    private func cancelConnectionsLocked() {
        let active = connections.values
        connections.removeAll()
        for conn in active { conn.cancel() }
    }
}
