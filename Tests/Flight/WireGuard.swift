import CryptoKit
import Foundation

/// Offline verification of MuseGhost's WireGuard responder: BLAKE2s vectors,
/// IPv4 packet reflection and checksum invariance, replay protection, and a
/// full Noise_IKpsk2 handshake + transport + rekey round trip.
@main struct WireGuardChecks {
    static var count = 0
    static func check(_ ok: Bool, _ name: String) {
        precondition(ok, name)
        count += 1
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// Independent WireGuard initiator for round-trip testing.
    struct TestInitiator {
        let clientKey: Curve25519.KeyAgreement.PrivateKey
        let serverPublicKey: Curve25519.KeyAgreement.PublicKey
        private(set) var senderIndex: UInt32 = 0
        private(set) var remoteIndex: UInt32 = 0
        private(set) var sendKey: SymmetricKey?
        private(set) var receiveKey: SymmetricKey?
        private var ePriv: Curve25519.KeyAgreement.PrivateKey?
        private var chainKey = Data()
        private var hash = Data()

        init(clientKey: Curve25519.KeyAgreement.PrivateKey, serverPublicKey: Curve25519.KeyAgreement.PublicKey) {
            self.clientKey = clientKey
            self.serverPublicKey = serverPublicKey
        }

        mutating func makeInitiation(index: UInt32, timestamp: Data) throws -> Data {
            precondition(timestamp.count == 12)
            senderIndex = index
            let e = Curve25519.KeyAgreement.PrivateKey()
            ePriv = e
            let ePub = e.publicKey.rawRepresentation

            var c = GhostWireGuardCore.initialChainKey
            var h = BLAKE2s.hash(GhostWireGuardCore.initialHash + serverPublicKey.rawRepresentation)

            c = GhostWireGuardCore.kdf1(key: c, input: ePub)
            h = BLAKE2s.hash(h + ePub)

            let (c1, k1) = GhostWireGuardCore.kdf2(key: c, input: try GhostWireGuardCore.dh(e, serverPublicKey))
            c = c1
            let encStatic = try GhostWireGuardCore.aeadSeal(
                key: SymmetricKey(data: k1),
                counter: 0,
                plaintext: clientKey.publicKey.rawRepresentation,
                aad: h
            )
            h = BLAKE2s.hash(h + encStatic)

            let (c2, k2) = GhostWireGuardCore.kdf2(key: c, input: try GhostWireGuardCore.dh(clientKey, serverPublicKey))
            c = c2
            let encTimestamp = try GhostWireGuardCore.aeadSeal(
                key: SymmetricKey(data: k2),
                counter: 0,
                plaintext: timestamp,
                aad: h
            )
            h = BLAKE2s.hash(h + encTimestamp)

            chainKey = c
            hash = h

            var msg = Data(capacity: 148)
            msg.append(contentsOf: [1, 0, 0, 0])
            GhostWireGuardCore.writeLE32(index, into: &msg)
            msg.append(ePub)
            msg.append(encStatic)
            msg.append(encTimestamp)
            let mac1Key = BLAKE2s.hash(GhostWireGuardCore.mac1Label + serverPublicKey.rawRepresentation)
            msg.append(BLAKE2s.hash(msg, key: mac1Key, digestLength: 16))
            msg.append(Data(repeating: 0, count: 16))
            return msg
        }

        mutating func consumeResponse(_ packet: Data) throws {
            precondition(packet.count == 92)
            let s = packet.startIndex
            precondition(packet[s] == 2 && packet[s + 1] == 0 && packet[s + 2] == 0 && packet[s + 3] == 0)

            let mac1Key = BLAKE2s.hash(GhostWireGuardCore.mac1Label + clientKey.publicKey.rawRepresentation)
            let expectedMac1 = BLAKE2s.hash(Data(packet[s..<(s + 60)]), key: mac1Key, digestLength: 16)
            precondition(expectedMac1 == Data(packet[(s + 60)..<(s + 76)]), "response mac1")

            let respIndex = GhostWireGuardCore.readLE32(packet, at: 4)
            let echoIndex = GhostWireGuardCore.readLE32(packet, at: 8)
            precondition(echoIndex == senderIndex, "receiver index matches initiator sender index")

            let eRespData = Data(packet[(s + 12)..<(s + 44)])
            let encNothing = Data(packet[(s + 44)..<(s + 60)])
            let eResp = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: eRespData)
            guard let ePriv else { preconditionFailure("missing initiator ephemeral") }

            var c = GhostWireGuardCore.kdf1(key: chainKey, input: eRespData)
            var h = BLAKE2s.hash(hash + eRespData)
            c = GhostWireGuardCore.kdf1(key: c, input: try GhostWireGuardCore.dh(ePriv, eResp))
            c = GhostWireGuardCore.kdf1(key: c, input: try GhostWireGuardCore.dh(clientKey, eResp))
            let (c3, tau, k3) = GhostWireGuardCore.kdf3(key: c, input: Data(repeating: 0, count: 32))
            c = c3
            h = BLAKE2s.hash(h + tau)

            let nothing = try GhostWireGuardCore.aeadOpen(key: SymmetricKey(data: k3), counter: 0, ciphertext: encNothing, aad: h)
            precondition(nothing.isEmpty, "response payload is empty")

            let (sendData, recvData) = GhostWireGuardCore.kdf2(key: c, input: Data())
            remoteIndex = respIndex
            sendKey = SymmetricKey(data: sendData)
            receiveKey = SymmetricKey(data: recvData)
        }

        func encryptTransport(counter: UInt64, payload: Data) throws -> Data {
            guard let sendKey else { preconditionFailure("no transport key") }
            var padded = payload
            if !padded.isEmpty {
                let rem = padded.count % 16
                if rem != 0 { padded.append(Data(repeating: 0, count: 16 - rem)) }
            }
            let encrypted = try GhostWireGuardCore.aeadSeal(key: sendKey, counter: counter, plaintext: padded, aad: Data())
            var packet = Data(capacity: 16 + encrypted.count)
            packet.append(contentsOf: [4, 0, 0, 0])
            GhostWireGuardCore.writeLE32(remoteIndex, into: &packet)
            GhostWireGuardCore.writeLE64(counter, into: &packet)
            packet.append(encrypted)
            return packet
        }

        func decryptTransport(_ packet: Data) throws -> (counter: UInt64, payload: Data) {
            guard let receiveKey else { preconditionFailure("no receive key") }
            precondition(packet.count >= 32)
            let s = packet.startIndex
            precondition(packet[s] == 4 && packet[s + 1] == 0 && packet[s + 2] == 0 && packet[s + 3] == 0)
            precondition(GhostWireGuardCore.readLE32(packet, at: 4) == senderIndex, "reply targets initiator index")
            let counter = GhostWireGuardCore.readLE64(packet, at: 8)
            let plain = try GhostWireGuardCore.aeadOpen(
                key: receiveKey,
                counter: counter,
                ciphertext: Data(packet[(s + 16)...]),
                aad: Data()
            )
            return (counter, plain)
        }
    }

    static func main() throws {
        blake2sVectors()
        ipv4Reflection()
        replayWindow()
        try handshakeAndTransport()
        print("Passed \(count) WireGuard checks.")
    }

    static func blake2sVectors() {
        // RFC 7693 Appendix B and multi-block / keyed / HMAC vectors.
        check(
            hex(BLAKE2s.hash(Data())) == "69217a3079908094e11121d042354a7c1f55b6482ca1a51e1b250dfd1ed0eef9",
            "BLAKE2s-256 empty"
        )
        check(
            hex(BLAKE2s.hash(Data("abc".utf8))) == "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982",
            "BLAKE2s-256 abc"
        )
        check(
            hex(BLAKE2s.hash(Data(UInt8(0)..<UInt8(64)))) == "56f34e8b96557e90c1f24b52d0c89d51086acf1b00f634cf1dde9233b8eaaa3e",
            "BLAKE2s-256 exact 64-byte block"
        )
        check(
            hex(BLAKE2s.hash(Data(UInt8(0)..<UInt8(100)))) == "81dcc3a505eace3f879d8f702776770f9df50e521d1428a85daf04f9ad2150e0",
            "BLAKE2s-256 multi-block 100 bytes"
        )
        let key32 = Data(UInt8(0)..<UInt8(32))
        check(
            hex(BLAKE2s.hash(Data(), key: key32, digestLength: 16)) == "9536f9b267655743dee97b8a670f9f53",
            "BLAKE2s-128 keyed empty"
        )
        check(
            hex(BLAKE2s.hash(Data("abc".utf8), key: key32, digestLength: 16)) == "61ba5f165c194692e09d12520cc4c74a",
            "BLAKE2s-128 keyed abc"
        )
        check(
            hex(BLAKE2s.hash(Data(UInt8(0)..<UInt8(70)), key: key32, digestLength: 16)) == "ec3e1efa5ed195eff667e16b1af1e39e",
            "BLAKE2s-128 keyed multi-block"
        )
        check(
            hex(GhostWireGuardCore.initialChainKey) == "60e26daef327efc02ec335e2a025d2d016eb4206f87277f52d38d1988b78cd36",
            "WireGuard InitialChainKey"
        )
        check(
            hex(GhostWireGuardCore.initialHash) == "2211b361081ac566691243db458ad5322d9c6c662293e8b70ee19c65ba079ef3",
            "WireGuard InitialHash"
        )
        check(
            hex(BLAKE2s.hmac(key: GhostWireGuardCore.initialChainKey, message: Data("test-input".utf8)))
                == "10c95730845418ac62c096a90be4c49e4a2ab576b360cd9577c0f50706897821",
            "HMAC-BLAKE2s-256"
        )
    }

    static func transportChecksum(src: [UInt8], dst: [UInt8], proto: UInt8, segment: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        func addBytes(_ bytes: [UInt8]) {
            var i = 0
            while i + 1 < bytes.count {
                sum += (UInt32(bytes[i]) << 8) | UInt32(bytes[i + 1])
                i += 2
            }
            if i < bytes.count { sum += UInt32(bytes[i]) << 8 }
        }
        addBytes(src)
        addBytes(dst)
        sum += UInt32(proto)
        sum += UInt32(segment.count)
        addBytes(segment)
        while (sum >> 16) != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum & 0xFFFF)
    }

    static func buildIPv4(src: [UInt8], dst: [UInt8], proto: UInt8, payload: [UInt8]) -> Data {
        let total = 20 + payload.count
        var header: [UInt8] = [
            0x45, 0x00, UInt8(total >> 8), UInt8(total & 0xFF),
            0x12, 0x34, 0x40, 0x00,
            64, proto, 0x00, 0x00,
            src[0], src[1], src[2], src[3],
            dst[0], dst[1], dst[2], dst[3],
        ]
        let csum = GhostWireGuardCore.ipv4Checksum(header, length: 20)
        header[10] = UInt8(csum >> 8)
        header[11] = UInt8(csum & 0xFF)
        return Data(header + payload)
    }

    static func buildTCPPacket(src: [UInt8], dst: [UInt8], body: Data) -> Data {
        var tcp: [UInt8] = [
            0xD4, 0x31, 0xC0, 0x00, // sport 54321 -> dport 49152
            0x00, 0x00, 0x00, 0x01, // seq
            0x00, 0x00, 0x00, 0x00, // ack
            0x50, 0x18, 0xFF, 0xFF, // data offset 5 (20 bytes), PSH|ACK, window
            0x00, 0x00, 0x00, 0x00, // checksum, urgent
        ] + [UInt8](body)
        let csum = transportChecksum(src: src, dst: dst, proto: 6, segment: tcp)
        tcp[16] = UInt8(csum >> 8)
        tcp[17] = UInt8(csum & 0xFF)
        return buildIPv4(src: src, dst: dst, proto: 6, payload: tcp)
    }

    static func buildUDPPacket(src: [UInt8], dst: [UInt8], body: Data) -> Data {
        let len = 8 + body.count
        var udp: [UInt8] = [
            0xD4, 0x31, 0xC0, 0x00,
            UInt8(len >> 8), UInt8(len & 0xFF),
            0x00, 0x00,
        ] + [UInt8](body)
        let csum = transportChecksum(src: src, dst: dst, proto: 17, segment: udp)
        udp[6] = UInt8(csum >> 8)
        udp[7] = UInt8(csum & 0xFF)
        return buildIPv4(src: src, dst: dst, proto: 17, payload: udp)
    }

    static func verifyIPv4AndTransport(_ packet: Data, proto: UInt8) -> Bool {
        let bytes = [UInt8](packet)
        guard bytes.count >= 20 else { return false }
        let ihl = Int(bytes[0] & 0x0F) * 4
        guard (bytes[0] >> 4) == 4, ihl >= 20, ihl <= bytes.count else { return false }
        var ipSum: UInt32 = 0
        for i in stride(from: 0, to: ihl, by: 2) {
            ipSum += (UInt32(bytes[i]) << 8) | UInt32(bytes[i + 1])
        }
        while (ipSum >> 16) != 0 { ipSum = (ipSum & 0xFFFF) + (ipSum >> 16) }
        guard ipSum == 0xFFFF else { return false }
        let src = Array(bytes[12..<16]), dst = Array(bytes[16..<20])
        let segment = Array(bytes[ihl...])
        return transportChecksum(src: src, dst: dst, proto: proto, segment: segment) == 0
    }

    static func ipv4Reflection() {
        let tcp = buildTCPPacket(src: [10, 7, 0, 2], dst: [10, 7, 0, 1], body: Data("museghost-probe".utf8))
        let paddedTCP = tcp + Data(repeating: 0, count: 11)
        guard let reflectedTCP = GhostWireGuardCore.reflectIPv4(paddedTCP) else {
            preconditionFailure("TCP reflection failed")
        }
        check(reflectedTCP.count == tcp.count, "reflection trims trailing WireGuard padding")
        check([UInt8](reflectedTCP[12..<16]) == [10, 7, 0, 1], "reflected TCP src is 10.7.0.1")
        check([UInt8](reflectedTCP[16..<20]) == [10, 7, 0, 2], "reflected TCP dst is 10.7.0.2")
        check(verifyIPv4AndTransport(reflectedTCP, proto: 6), "reflected IPv4 + TCP checksums valid")

        let udp = buildUDPPacket(src: [10, 7, 0, 2], dst: [10, 7, 0, 1], body: Data("hello-udp".utf8))
        guard let reflectedUDP = GhostWireGuardCore.reflectIPv4(udp) else {
            preconditionFailure("UDP reflection failed")
        }
        check([UInt8](reflectedUDP[12..<16]) == [10, 7, 0, 1] && [UInt8](reflectedUDP[16..<20]) == [10, 7, 0, 2], "reflected UDP addresses")
        check(verifyIPv4AndTransport(reflectedUDP, proto: 17), "reflected IPv4 + UDP checksums valid")

        // Out-of-scope or malformed packets are dropped.
        let wrongDst = buildTCPPacket(src: [10, 7, 0, 2], dst: [8, 8, 8, 8], body: Data([1, 2]))
        check(GhostWireGuardCore.reflectIPv4(wrongDst) == nil, "non-10.7.0.1 destination dropped")
        let wrongSrc = buildTCPPacket(src: [192, 168, 1, 5], dst: [10, 7, 0, 1], body: Data([1, 2]))
        check(GhostWireGuardCore.reflectIPv4(wrongSrc) == nil, "non-10.7.0.2 source dropped")
        check(GhostWireGuardCore.reflectIPv4(Data([0x60] + [UInt8](repeating: 0, count: 39))) == nil, "IPv6 packet dropped")
        check(GhostWireGuardCore.reflectIPv4(Data([0x45, 0x00, 0x00])) == nil, "truncated IPv4 dropped")
    }

    static func replayWindow() {
        var window = GhostWireGuardCore.ReplayWindow()
        check(window.canAccept(0), "counter 0 initially accepted")
        window.record(0)
        check(!window.canAccept(0), "counter 0 duplicate rejected")

        for c: UInt64 in [10, 5, 9, 1] {
            check(window.canAccept(c), "out-of-order counter \(c) accepted")
            window.record(c)
            check(!window.canAccept(c), "counter \(c) duplicate rejected")
        }

        window.record(2050)
        check(!window.canAccept(2), "counter at edge behind window rejected")
        check(window.canAccept(3), "counter inside window accepted")
        window.record(3)
        check(!window.canAccept(3), "recorded counter inside window rejected on repeat")

        window.record(100_000)
        check(!window.canAccept(2050), "stale counter after big jump rejected")
        check(window.canAccept(99_999), "recent counter after big jump accepted")
        check(!window.canAccept(GhostWireGuardCore.rejectAfterMessages), "counter at rejectAfterMessages rejected")
    }

    static func tai64n(seconds: UInt64, nanos: UInt32 = 0) -> Data {
        var out = Data(capacity: 12)
        var s = (seconds + (UInt64(1) << 62)).bigEndian
        var n = nanos.bigEndian
        withUnsafeBytes(of: &s) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &n) { out.append(contentsOf: $0) }
        return out
    }

    static func handshakeAndTransport() throws {
        let serverKey = Curve25519.KeyAgreement.PrivateKey()
        let clientKey = Curve25519.KeyAgreement.PrivateKey()
        let pair = GhostWireGuardKeys.Pair(server: serverKey, client: clientKey)
        let config = GhostWireGuardKeys.configText(for: pair)
        check(config.contains("PrivateKey = \(clientKey.rawRepresentation.base64EncodedString())"), "config client private key")
        check(config.contains("PublicKey = \(serverKey.publicKey.rawRepresentation.base64EncodedString())"), "config server public key")
        check(config.contains("Address = 10.7.0.2/32") && config.contains("MTU = 1280"), "config interface fields")
        check(config.contains("AllowedIPs = 10.7.0.1/32") && config.contains("Endpoint = 127.0.0.1:51820") && config.contains("PersistentKeepalive = 25"), "config peer fields")
        check(!config.contains("DNS"), "config leaves DNS untouched")

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var responder = GhostWireGuardCore(serverKey: serverKey, clientPublicKey: clientKey.publicKey)
        var initiator = TestInitiator(clientKey: clientKey, serverPublicKey: serverKey.publicKey)

        // Wrong client key is rejected.
        var rogue = TestInitiator(clientKey: Curve25519.KeyAgreement.PrivateKey(), serverPublicKey: serverKey.publicKey)
        let rogueInit = try rogue.makeInitiation(index: 0xAABBCCDD, timestamp: tai64n(seconds: 100))
        check(responder.process(rogueInit, now: t0) == nil, "unknown client static key rejected")

        // Corrupted mac1 is rejected.
        var badMac = try initiator.makeInitiation(index: 0x11223344, timestamp: tai64n(seconds: 100))
        badMac[120] ^= 0xFF
        check(responder.process(badMac, now: t0) == nil, "corrupted mac1 rejected")

        // Valid handshake initiation and response.
        let init1 = try initiator.makeInitiation(index: 0x11223344, timestamp: tai64n(seconds: 101))
        guard let resp1 = responder.process(init1, now: t0) else {
            preconditionFailure("valid initiation rejected")
        }
        check(resp1.count == 92 && responder.handshakes == 1, "handshake response produced")
        try initiator.consumeResponse(resp1)

        // Replaying the same initiation timestamp is rejected.
        check(responder.process(init1, now: t0) == nil, "replayed initiation timestamp rejected")

        // Empty keepalive packet is accepted with no reply, and replay is rejected.
        let keepalive = try initiator.encryptTransport(counter: 0, payload: Data())
        check(responder.process(keepalive, now: t0) == nil, "keepalive returns no reply")

        // Full IPv4+TCP transport round trip and reflection check.
        let probeBody = Data("0123456789abcdef".utf8)
        let tcpPacket = buildTCPPacket(src: [10, 7, 0, 2], dst: [10, 7, 0, 1], body: probeBody)
        let wire1 = try initiator.encryptTransport(counter: 1, payload: tcpPacket)
        guard let wireReply1 = responder.process(wire1, now: t0) else {
            preconditionFailure("transport packet dropped")
        }
        let (replyCounter1, decrypted1) = try initiator.decryptTransport(wireReply1)
        check(replyCounter1 == 0, "responder send counter starts at 0")
        let reflected1 = Data(decrypted1.prefix(tcpPacket.count))
        check([UInt8](reflected1[12..<16]) == [10, 7, 0, 1] && [UInt8](reflected1[16..<20]) == [10, 7, 0, 2], "transport swapped IPv4 addresses")
        check(reflected1.suffix(probeBody.count) == probeBody, "transport preserved payload")
        check(verifyIPv4AndTransport(reflected1, proto: 6), "transport preserved valid IPv4+TCP checksums")

        // Out-of-order packets work; replays are dropped.
        let wire3 = try initiator.encryptTransport(counter: 3, payload: tcpPacket)
        let wire2 = try initiator.encryptTransport(counter: 2, payload: tcpPacket)
        check(responder.process(wire3, now: t0) != nil, "counter 3 accepted")
        check(responder.process(wire2, now: t0) != nil, "out-of-order counter 2 accepted")
        check(responder.process(wire2, now: t0) == nil, "replayed counter 2 rejected")
        check(responder.process(wire1, now: t0) == nil, "replayed counter 1 rejected")

        // Forged packet with huge counter must not advance the replay window.
        var forged = try initiator.encryptTransport(counter: 5000, payload: tcpPacket)
        forged[forged.count - 1] ^= 0x01
        check(responder.process(forged, now: t0) == nil, "forged packet rejected")
        let wire4 = try initiator.encryptTransport(counter: 4, payload: tcpPacket)
        check(responder.process(wire4, now: t0) != nil, "counter 4 still accepted after forged high counter")

        // Fresh handshake (rekey) succeeds at any time while previous session briefly still works.
        var initiator2 = TestInitiator(clientKey: clientKey, serverPublicKey: serverKey.publicKey)
        let init2 = try initiator2.makeInitiation(index: 0x55667788, timestamp: tai64n(seconds: 102))
        guard let resp2 = responder.process(init2, now: t0.addingTimeInterval(30)) else {
            preconditionFailure("rekey initiation rejected")
        }
        check(responder.handshakes == 2, "rekey handshake counted")
        try initiator2.consumeResponse(resp2)

        let rekeyWire = try initiator2.encryptTransport(counter: 0, payload: tcpPacket)
        guard let rekeyReply = responder.process(rekeyWire, now: t0.addingTimeInterval(30)) else {
            preconditionFailure("post-rekey transport dropped")
        }
        let (rekeyCounter, rekeyDecrypted) = try initiator2.decryptTransport(rekeyReply)
        check(rekeyCounter == 0 && verifyIPv4AndTransport(Data(rekeyDecrypted.prefix(tcpPacket.count)), proto: 6), "post-rekey reflection works")

        // In-flight packet on previous session still decrypts before expiry.
        let prevWire = try initiator.encryptTransport(counter: 5, payload: tcpPacket)
        check(responder.process(prevWire, now: t0.addingTimeInterval(31)) != nil, "previous session accepts in-flight packet")

        // Expired session (>= 180s) is rejected.
        let expiredWire = try initiator.encryptTransport(counter: 6, payload: tcpPacket)
        check(responder.process(expiredWire, now: t0.addingTimeInterval(181)) == nil, "expired session rejected")
    }
}
