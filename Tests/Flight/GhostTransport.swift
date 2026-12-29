// MuseGhost: offline tests for Noise XX transport, /api/gadget/control framing,
// link.register payload shape, GhostDispatcher/GhostSafetyGate enforcement, and
// Community Pairing v5 protocol vectors.
//
// Pairing v5 and VM selection test vectors are from the Muse Gadget SDK
// (link_pairing_v5.json, vm-select-v1.json, commit 6a1630e,
// Copyright (c) Meta Platforms, Inc. and affiliates, Apache-2.0) via
// notef-neighbor/musedive-iphone (Tests/MuseProtocolTests.swift, Apache-2.0).

import CryptoKit
import Foundation

/// Independent Noise_XX_25519_AESGCM_SHA256 responder implemented solely with
/// CryptoKit primitives so tests verify GhostNoiseXXInitiator end-to-end
/// without sharing handshake code.
private final class IndependentNoiseXXResponder {
    private var ck: Data
    private var h: Data
    private var key: SymmetricKey?
    private var nonce: UInt64 = 0
    private var ePriv: Curve25519.KeyAgreement.PrivateKey?
    private var sPriv: Curve25519.KeyAgreement.PrivateKey?
    private var rePub: Data?

    init() {
        let name = Data("Noise_XX_25519_AESGCM_SHA256".utf8)
        var padded = Data(repeating: 0, count: 32)
        padded.replaceSubrange(0..<name.count, with: name)
        ck = padded
        h = padded
        mixHash(Data())
    }

    var handshakeHash: Data { h }

    private func mixHash(_ data: Data) {
        var hasher = SHA256()
        hasher.update(data: h)
        hasher.update(data: data)
        h = Data(hasher.finalize())
    }

    private static func hkdf2(ck: Data, ikm: Data) -> (Data, Data) {
        let temp = Data(HMAC<SHA256>.authenticationCode(for: ikm, using: SymmetricKey(data: ck)))
        let out1 = Data(HMAC<SHA256>.authenticationCode(for: Data([0x01]), using: SymmetricKey(data: temp)))
        var in2 = out1
        in2.append(0x02)
        let out2 = Data(HMAC<SHA256>.authenticationCode(for: in2, using: SymmetricKey(data: temp)))
        return (out1, out2)
    }

    private func mixKey(_ ikm: Data) {
        let (nextCK, tempK) = Self.hkdf2(ck: ck, ikm: ikm)
        ck = nextCK
        key = SymmetricKey(data: tempK)
        nonce = 0
    }

    private static func iv(_ n: UInt64) throws -> AES.GCM.Nonce {
        var raw = Data([0, 0, 0, 0])
        var be = n.bigEndian
        withUnsafeBytes(of: &be) { raw.append(contentsOf: $0) }
        return try AES.GCM.Nonce(data: raw)
    }

    private func encryptAndHash(_ pt: Data) throws -> Data {
        guard let key else {
            mixHash(pt)
            return pt
        }
        let sealed = try AES.GCM.seal(pt, using: key, nonce: try Self.iv(nonce), authenticating: h)
        nonce += 1
        let ct = sealed.ciphertext + sealed.tag
        mixHash(ct)
        return ct
    }

    private func decryptAndHash(_ ct: Data) throws -> Data {
        guard let key else {
            mixHash(ct)
            return ct
        }
        let box = try AES.GCM.SealedBox(nonce: try Self.iv(nonce), ciphertext: ct.dropLast(16), tag: ct.suffix(16))
        nonce += 1
        let pt = try AES.GCM.open(box, using: key, authenticating: h)
        mixHash(ct)
        return pt
    }

    private static func dh(_ priv: Curve25519.KeyAgreement.PrivateKey, _ pubBytes: Data) throws -> Data {
        let pub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: pubBytes)
        return try priv.sharedSecretFromKeyAgreement(with: pub).withUnsafeBytes { Data($0) }
    }

    func respondToMessage1(_ msg1: Data, payload: Data) throws -> Data {
        precondition(msg1.count >= 32)
        let re = Data(msg1.prefix(32))
        rePub = re
        mixHash(re)
        _ = try decryptAndHash(Data(msg1.dropFirst(32)))

        let e = Curve25519.KeyAgreement.PrivateKey()
        ePriv = e
        mixHash(e.publicKey.rawRepresentation)
        mixKey(try Self.dh(e, re))

        let s = Curve25519.KeyAgreement.PrivateKey()
        sPriv = s
        let encS = try encryptAndHash(s.publicKey.rawRepresentation)
        mixKey(try Self.dh(s, re))

        let encPayload = try encryptAndHash(payload)
        return e.publicKey.rawRepresentation + encS + encPayload
    }

    func consumeMessage3(_ msg3: Data) throws {
        precondition(msg3.count >= 64)
        let rs = try decryptAndHash(Data(msg3.prefix(48)))
        guard let ePriv else { preconditionFailure("missing responder e") }
        mixKey(try Self.dh(ePriv, rs))
        _ = try decryptAndHash(Data(msg3.dropFirst(48)))
    }

    func split() throws -> (send: GhostCipherState, recv: GhostCipherState) {
        let (k1, k2) = Self.hkdf2(ck: ck, ikm: Data())
        let c1 = GhostCipherState()
        let c2 = GhostCipherState()
        try c1.initializeKey(k1)
        try c2.initializeKey(k2)
        return (send: c2, recv: c1)
    }
}

@MainActor private final class FakeGhostPhone: GhostPhone {
    var health = GhostHealth(paired: true, connected: true, tunnelOK: true, waiting: true)
    var screenText = ""
    var jpegData: Data? = Data([0xFF, 0xD8, 0xFF, 0xD9])
    var allowOwner = false
    var askedTitles = [String]()
    var performed = [Gesture]()

    func screenJPEG() async -> Data? { jpegData }

    func perform(_ gesture: Gesture) async throws -> Bool {
        performed.append(gesture)
        return true
    }

    func askOwner(_ ask: OwnerAsk) async -> Bool {
        askedTitles.append(ask.text)
        return allowOwner
    }
}

@main struct GhostTransportChecks {
    static var count = 0

    static func check(_ ok: Bool, _ name: String) {
        precondition(ok, name)
        count += 1
    }

    static func hexData(_ hex: String) -> Data {
        var out = Data()
        var i = hex.startIndex
        while i < hex.endIndex {
            let next = hex.index(i, offsetBy: 2)
            out.append(UInt8(hex[i..<next], radix: 16)!)
            i = next
        }
        return out
    }

    static func dataHex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    @MainActor static func main() async throws {
        try testNoiseXXAndFraming()
        try testControlFramingEdgeCases()
        try testRegisterPayloadShape()
        await testDispatcherAndSafetyGate()
        try testPairingV5Vectors()
        try testBLEFramingAndVMSelection()
        testHostAllowlistAndRecordValidation()
        try testLinkChatWireFramingAndReducer()
        try testChatSessionIdPersistenceShape()
        print("Passed \(count) Ghost transport checks.")
    }

    static func testNoiseXXAndFraming() throws {
        // Full Noise XX handshake against independent CryptoKit responder.
        let initiator = GhostNoiseXXInitiator()
        let responder = IndependentNoiseXXResponder()
        try initiator.initialize()

        let msg1 = try initiator.writeMessage1()
        check(msg1.count == 32, "Noise msg1 is 32-byte ephemeral pubkey")

        let serverPayload = Data("muse-vm-ready".utf8)
        let msg2 = try responder.respondToMessage1(msg1, payload: serverPayload)
        let receivedPayload = try initiator.readMessage2(msg2)
        check(receivedPayload == serverPayload, "Noise msg2 payload round-trips")

        let msg3 = try initiator.writeMessage3()
        try responder.consumeMessage3(msg3)
        check(initiator.handshakeHash == responder.handshakeHash, "Noise handshake hashes match")

        let (iSend, iRecv) = try initiator.split()
        let (rSend, rRecv) = try responder.split()
        let client = GhostNoiseTransport(send: iSend, recv: iRecv)

        // Open POST /api/gadget/control stream on .gadget service.
        let (sid, reqFrames) = try client.startStreamRequest(
            method: "POST",
            path: "/api/gadget/control",
            service: .gadget
        )
        check(sid == 1, "first stream id is 1")
        check(reqFrames.count == 1, "control stream open fits in 1 Noise frame")

        let plainReq = try rRecv.decrypt(ad: Data(), ciphertext: reqFrames[0])
        let respDecoder = GhostNoiseFrameDecoder()
        let assembledReq = try respDecoder.decode(plainReq)
        check(assembledReq != nil, "responder reassembled control request")
        let svcReq = try GhostServiceRequest.decode(assembledReq!)
        check(svcReq.service == .gadget, "service type is .gadget")
        let sf = try GhostServiceFrame.decode(svcReq.payload)
        check(sf.streamId == 1, "service frame stream id is 1")
        if case .request(let appReq) = sf.payload {
            check(appReq.verb == "POST", "stream verb is POST")
            check(appReq.path == "/api/gadget/control", "stream path is /api/gadget/control")
            check(appReq.endBody == false, "control stream stays open")
        } else {
            preconditionFailure("expected .request payload")
        }

        // Send a multi-chunk (>65489 B) length-prefixed JSON control message and verify reassembly.
        let bigText = String(repeating: "G", count: 80_000)
        let bigResult: [String: Any] = [
            "method": "link.result",
            "id": "inv-big",
            "ok": true,
            "payload": ["text": bigText],
        ]
        let bigFramed = try GhostControlFraming.encode(bigResult)
        let wireChunks = try client.encryptBodyChunk(streamId: sid, data: bigFramed, service: .gadget)
        check(wireChunks.count == 2, "80KB control message splits into 2 Noise chunks")

        var reassembledBody: Data?
        for chunk in wireChunks {
            let plain = try rRecv.decrypt(ad: Data(), ciphertext: chunk)
            reassembledBody = try respDecoder.decode(plain)
        }
        check(reassembledBody != nil, "multi-chunk Noise body reassembled")
        let bodySvcReq = try GhostServiceRequest.decode(reassembledBody!)
        let bodyFrame = try GhostServiceFrame.decode(bodySvcReq.payload)
        if case .bodyChunk(let bodyChunk) = bodyFrame.payload {
            let ctrlDec = GhostControlDecoder()
            let msgs = try ctrlDec.feed(bodyChunk.data)
            check(msgs.count == 1, "decoded 1 large control message")
            check((msgs[0]["id"] as? String) == "inv-big", "large control message id preserved")
            let payload = msgs[0]["payload"] as? [String: Any]
            check((payload?["text"] as? String) == bigText, "large control message text preserved")
        } else {
            preconditionFailure("expected .bodyChunk payload")
        }

        // Server sends HTTP 200 response carrying a length-prefixed link.invoke back to client.
        let invokeFramed = try GhostControlFraming.encode([
            "method": "link.invoke",
            "id": "inv-42",
            "command": "phone.screen",
            "params": [String: Any](),
        ])
        let respFrame = GhostServiceFrame(
            streamId: sid,
            payload: .response(GhostApplicationResponse(status: 200, body: invokeFramed, endBody: false))
        )
        let svcResp = GhostServiceResponse(payload: respFrame.encode()).encode()
        let respWire = try GhostNoiseFrame.split(svcResp).map { try rSend.encrypt(ad: Data(), plaintext: $0) }
        var decodedFrame: GhostServiceFrame?
        for frameBytes in respWire {
            decodedFrame = try client.decryptFrame(frameBytes)
        }
        if case .response(let appResp) = decodedFrame?.payload {
            check(appResp.status == 200, "response status is 200")
            let ctrlDec = GhostControlDecoder()
            let msgs = try ctrlDec.feed(appResp.body)
            check(msgs.count == 1, "decoded 1 inbound invoke")
            check((msgs[0]["method"] as? String) == "link.invoke", "inbound method is link.invoke")
            check((msgs[0]["command"] as? String) == "phone.screen", "inbound command is phone.screen")
        } else {
            preconditionFailure("expected .response frame")
        }

        // Security: low-order X25519 key in message 2 must be rejected.
        let badInit = GhostNoiseXXInitiator()
        try badInit.initialize()
        _ = try badInit.writeMessage1()
        var threwLowOrder = false
        do {
            _ = try badInit.readMessage2(Data(repeating: 0, count: 96))
        } catch {
            threwLowOrder = true
        }
        check(threwLowOrder, "low-order X25519 public key rejected")

        // Security: tampered transport ciphertext fails and poisons the cipher state.
        let goodWire = try rSend.encrypt(ad: Data(), plaintext: Data("ok".utf8))
        var badWire = goodWire
        badWire[badWire.count - 1] ^= 0xFF
        var threwTamper = false
        do {
            _ = try iRecv.decrypt(ad: Data(), ciphertext: badWire)
        } catch {
            threwTamper = true
        }
        check(threwTamper, "tampered ciphertext rejected")
        var threwPoisoned = false
        do {
            _ = try iRecv.decrypt(ad: Data(), ciphertext: goodWire)
        } catch GhostNoiseError.poisoned {
            threwPoisoned = true
        } catch {
            threwPoisoned = false
        }
        check(threwPoisoned, "cipher state poisoned after decrypt failure")
    }

    static func testControlFramingEdgeCases() throws {
        // Byte-by-byte fragmented delivery and concatenated back-to-back messages.
        let m1 = try GhostControlFraming.encode(["method": "link.invoke", "id": "1", "command": "device.health"])
        let m2 = try GhostControlFraming.encode(["method": "link.invoke", "id": "2", "command": "device.guide"])
        let combined = m1 + m2

        let decoder = GhostControlDecoder()
        var decoded = [[String: Any]]()
        for byte in combined {
            decoded.append(contentsOf: try decoder.feed(Data([byte])))
        }
        check(decoded.count == 2, "byte-by-byte framing decoded both messages")
        check((decoded[0]["id"] as? String) == "1" && (decoded[1]["id"] as? String) == "2", "message ordering preserved")

        // Oversized length prefix (> 4 MiB) is rejected.
        var huge = Data()
        var len = UInt32(5 * 1024 * 1024).littleEndian
        withUnsafeBytes(of: &len) { huge.append(contentsOf: $0) }
        var threwTooLarge = false
        do {
            _ = try GhostControlDecoder().feed(huge)
        } catch GhostNoiseError.payloadTooLarge {
            threwTooLarge = true
        }
        check(threwTooLarge, "oversized inbound control frame rejected")

        // 256 KiB budget helper strips oversized jpeg_base64 cleanly (top-level and nested batch screen).
        let oversizedResult: [String: Any] = [
            "method": "link.result",
            "id": "scr-1",
            "ok": true,
            "payload": [
                "jpeg_base64": String(repeating: "A", count: 300_000),
                "text": "Home",
            ],
        ]
        let budgeted = try GhostLinkProtocol.encodeResultWithinBudget(oversizedResult)
        check(budgeted.count <= GhostControlFraming.maxControlMessageBytes, "budgeted result fits 256 KiB")
        let unpacked = try GhostControlDecoder().feed(budgeted)
        let payload = unpacked.first?["payload"] as? [String: Any]
        check(payload?["jpeg_base64"] == nil, "oversized jpeg_base64 omitted")
        check((payload?["image_omitted"] as? String) == "exceeded_256kb_budget", "image_omitted reason recorded")
        check((payload?["text"] as? String) == "Home", "screen text preserved after omitting image")

        let oversizedBatch: [String: Any] = [
            "method": "link.result",
            "id": "batch-1",
            "ok": true,
            "payload": [
                "completed": 1,
                "total": 1,
                "results": [
                    ["index": 0, "action": "screen", "ok": true, "screen": [
                        "mode": "both",
                        "text": "Step screen",
                        "jpeg_base64": String(repeating: "B", count: 180_000),
                    ] as [String: Any]],
                ],
                "screen": [
                    "mode": "both",
                    "text": "Final OCR",
                    "jpeg_base64": String(repeating: "C", count: 180_000),
                ] as [String: Any],
            ] as [String: Any],
        ]
        let budgetedBatch = try GhostLinkProtocol.encodeResultWithinBudget(oversizedBatch)
        check(budgetedBatch.count <= GhostControlFraming.maxControlMessageBytes, "budgeted batch result fits 256 KiB")
        let unpackedBatch = try GhostControlDecoder().feed(budgetedBatch)
        let batchPayload = unpackedBatch.first?["payload"] as? [String: Any]
        let finalScreen = batchPayload?["screen"] as? [String: Any]
        check(finalScreen?["jpeg_base64"] == nil, "oversized nested batch screen jpeg omitted")
        check((finalScreen?["image_omitted"] as? String) == "exceeded_256kb_budget", "nested image_omitted recorded")
        check((finalScreen?["text"] as? String) == "Final OCR", "nested OCR text preserved")
    }

    static func testRegisterPayloadShape() throws {
        let msg = GhostLinkProtocol.registerMessage(id: "reg-001", nodeId: "gadget-a1b2c3")
        check((msg["type"] as? String) == "req", "register type is req")
        check((msg["id"] as? String) == "reg-001", "register id matches")
        check((msg["method"] as? String) == "link.register", "register method is link.register")

        guard let params = msg["params"] as? [String: Any] else {
            preconditionFailure("register params missing")
        }
        check((params["node_id"] as? String) == "gadget-a1b2c3", "register node_id matches")
        check((params["display_name"] as? String) == "MuseGhost iPhone", "register display_name")
        check((params["platform"] as? String) == "linux", "register platform is linux")
        check((params["device_family"] as? String) == "gadget", "register device_family is gadget")
        check((params["model_id"] as? String) == "museghost-iphone", "register model_id")
        check((params["is_wakeup_supported"] as? Bool) == false, "wakeup disabled")

        guard let commands = params["commands_v2"] as? [String: Any] else {
            preconditionFailure("register commands_v2 missing")
        }
        let expectedCommands = Set(GhostCommand.allCases.map(\.rawValue))
        check(Set(commands.keys) == expectedCommands, "commands_v2 declares exactly GhostCommand set")
        check(commands.count == 10, "exactly 10 commands registered (8 base + phone.batch + phone.task)")
        check(commands["phone.batch"] != nil, "phone.batch registered")
        check(commands["phone.task"] != nil, "phone.task registered")
        for disallowed in ["camera.capture", "phone.key", "phone.back", "phone.run", "shell.exec"] {
            check(commands[disallowed] == nil, "unregistered command \(disallowed) absent")
        }
        for name in expectedCommands {
            guard let spec = commands[name] as? [String: Any] else {
                preconditionFailure("command spec missing for \(name)")
            }
            check(spec["name"] == nil, "commands_v2 entry omits redundant name key")
            check((spec["description"] as? String)?.isEmpty == false, "command \(name) has description")
            check(spec["required"] is [String: Any], "command \(name) has required dict")
            check(spec["optional"] is [String: Any], "command \(name) has optional dict")
            let expectedTimeout: Int
            switch name {
            case "phone.batch": expectedTimeout = 60_000
            case "phone.task": expectedTimeout = 120_000
            default: expectedTimeout = 30_000
            }
            check((spec["timeout_ms"] as? Int) == expectedTimeout, "command \(name) timeout_ms is \(expectedTimeout)")
        }
        let screenSpec = commands["phone.screen"] as? [String: Any]
        let screenOpt = screenSpec?["optional"] as? [String: Any]
        check(screenOpt?["mode"] != nil, "phone.screen advertises optional mode")
        let batchSpec = commands["phone.batch"] as? [String: Any]
        let batchReq = batchSpec?["required"] as? [String: Any]
        check(batchReq?["steps"] != nil, "phone.batch requires steps")
        let taskSpec = commands["phone.task"] as? [String: Any]
        let taskReq = taskSpec?["required"] as? [String: Any]
        let taskOpt = taskSpec?["optional"] as? [String: Any]
        check(taskReq?["goal"] != nil, "phone.task requires goal")
        check(taskOpt?["plan"] != nil && taskOpt?["constraints"] != nil, "phone.task advertises plan and constraints")

        // Verify wire encoding succeeds and stays well within the control frame limit.
        let framed = try GhostControlFraming.encode(msg)
        check(framed.count < GhostControlFraming.maxControlMessageBytes, "register message fits control budget")
        let roundTripped = try GhostControlDecoder().feed(framed)
        check(roundTripped.count == 1 && (roundTripped[0]["method"] as? String) == "link.register", "register framing round-trip")
    }

    @MainActor static func testDispatcherAndSafetyGate() async {
        let phone = FakeGhostPhone()
        let dispatcher = GhostDispatcher(phone: phone)

        // Unknown command is explicitly refused.
        let unknown = await dispatcher.handleMessage([
            "method": "link.invoke",
            "id": "u-1",
            "command": "phone.key",
            "params": ["key": "enter"],
        ])
        check((unknown?["method"] as? String) == "link.result", "unknown reply method")
        check((unknown?["id"] as? String) == "u-1", "unknown reply id")
        check((unknown?["ok"] as? Bool) == false, "unknown command refused")
        check(phone.performed.isEmpty, "unknown command performs nothing")

        // Missing purpose on action command is refused.
        let noPurpose = await dispatcher.handleMessage([
            "method": "link.invoke",
            "id": "t-0",
            "command": "phone.tap",
            "params": ["x": 0.5, "y": 0.5],
        ])
        check((noPurpose?["ok"] as? Bool) == false, "tap without purpose refused")
        check(phone.performed.isEmpty, "tap without purpose performs nothing")

        // Boolean masquerading as numeric coordinate is refused.
        let boolCoord = await dispatcher.handleMessage([
            "method": "link.invoke",
            "id": "t-bool",
            "command": "phone.tap",
            "params": ["x": true, "y": 0.5, "purpose": "tap icon"] as [String: Any],
        ])
        check((boolCoord?["ok"] as? Bool) == false, "boolean coordinate refused")
        check(phone.performed.isEmpty, "boolean coordinate performs nothing")

        // Risky purpose triggers GhostSafetyGate; denial blocks perform.
        phone.allowOwner = false
        let denied = await dispatcher.handleMessage([
            "method": "link.invoke",
            "id": "t-risk",
            "command": "phone.tap",
            "params": ["x": 0.5, "y": 0.8, "purpose": "送信ボタンを押す"] as [String: Any],
        ])
        check((denied?["ok"] as? Bool) == false, "denied risky step refused")
        check(phone.askedTitles.count == 1, "owner was asked for risky Japanese purpose")
        check(phone.performed.isEmpty, "denied risky step never performs")

        // Risky visible screen text triggers GhostSafetyGate even with benign purpose.
        phone.screenText = "Total ¥1,200 確定する"
        let screenRisk = await dispatcher.handleMessage([
            "method": "link.invoke",
            "id": "t-screen-risk",
            "command": "phone.tap",
            "params": ["x": 0.5, "y": 0.8, "purpose": "tap blue button"] as [String: Any],
        ])
        check((screenRisk?["ok"] as? Bool) == false, "risky screen text refused on denial")
        check(phone.askedTitles.count == 2, "owner was asked due to risky screen text")
        check(phone.performed.isEmpty, "risky screen denial never performs")

        // Owner approval allows the risky step.
        phone.allowOwner = true
        let approved = await dispatcher.handleMessage([
            "method": "link.invoke",
            "id": "t-approved",
            "command": "phone.tap",
            "params": ["x": 0.25, "y": 0.75, "purpose": "send message"] as [String: Any],
        ])
        check((approved?["ok"] as? Bool) == true, "owner-approved risky step succeeds")
        check(phone.askedTitles.count == 3, "owner was asked before executing")
        check(phone.performed == [.tap(0.25, 0.75)], "approved tap delivered exact coordinates")

        // Benign tap on benign screen does not prompt and dispatches cleanly.
        phone.screenText = "Weather 21C"
        let benign = await dispatcher.handleMessage([
            "method": "link.invoke",
            "id": "t-benign",
            "command": "phone.tap",
            "params": ["x": 0.4, "y": 0.6, "purpose": "open forecast"] as [String: Any],
        ])
        check((benign?["ok"] as? Bool) == true, "benign tap succeeds")
        check(phone.askedTitles.count == 3, "benign tap did not prompt owner")
        check(phone.performed.last == .tap(0.4, 0.6), "benign tap gesture matches")

        // device.health and device.guide return expected payloads.
        let health = await dispatcher.handleMessage([
            "method": "link.invoke",
            "id": "h-1",
            "command": "device.health",
            "params": [String: Any](),
        ])
        check((health?["ok"] as? Bool) == true, "device.health ok")
        check(((health?["payload"] as? [String: Any])?["healthy"] as? Bool) == true, "device.health healthy=true")

        let guide = await dispatcher.handleMessage([
            "method": "link.invoke",
            "id": "g-1",
            "command": "device.guide",
            "params": [String: Any](),
        ])
        check((guide?["ok"] as? Bool) == true, "device.guide ok")
        let guideText = (guide?["payload"] as? [String: Any])?["guide"] as? String ?? ""
        check(guideText.contains("MuseGhost"), "device.guide text present")
        check(guideText.contains("phone.batch"), "device.guide recommends phone.batch")
        check(guideText.contains("phone.task"), "device.guide describes phone.task")
        check(guideText.lowercased().contains("ocr"), "device.guide describes OCR-first")
    }

    static func testPairingV5Vectors() throws {
        // Official Muse Gadget SDK link_pairing_v5.json `community_app_v5` vector.
        let devicePriv = try P256.KeyAgreement.PrivateKey(
            rawRepresentation: hexData("0000000000000000000000000000000000000000000000000000000000000002")
        )
        let session = GhostPairingSession(
            nodeId: "homelink-000001",
            deviceId: "hatch-link:02:00:00:00:00:01",
            mac: "02:00:00:00:00:01",
            firmwareVersion: "1.0.0",
            sdkToken: "mgst_testtoken"
        )
        let mobilePub = "BGsX0fLhLEJH-Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT-NC4v4af5uO5-tKfA-eFivOM1drMV7Oy7ZAaDe_UfU"
        let mobileNonce = "AAECAwQFBgcICQoLDA0ODw"
        let deviceNonce = try GhostBase64URL.decode("EBESExQVFhcYGRobHB0eHw")

        let ready = try session.handleHello([
            "action": "pairing_client_hello",
            "version": 5,
            "pairing_auth": "none",
            "pairing_policy": "confirm_app",
            "mobile_pub": mobilePub,
            "mobile_nonce": mobileNonce,
        ], devicePrivateKey: devicePriv, deviceNonce: deviceNonce)

        check(
            (ready["device_pub"] as? String) == "BHzyexiNA09-ilI4AwS1GsPAiWnid_IbNaYLSPxHZpl4B3dVENuO0EApPZrGn3Qw27p9reY86YIpngS3nSJ4c9E",
            "v5 device_pub vector"
        )
        check((ready["transcript_hash"] as? String) == "18Rs196tzddPGuj18pZ8rWObWYpwoDUIwocjnUASj_0", "v5 transcript_hash vector")
        check((ready["session_id"] as? String) == "z0eNLGw5mczvD4a1F2ubSQ", "v5 session_id vector")

        let keys = GhostPairingSession.deriveSessionKeys(
            ecdhSecret: hexData("7cf27b188d034f7e8a52380304b51ac3c08969e277f21b35a60b48fc47669978"),
            mobileNonce: try GhostBase64URL.decode(mobileNonce),
            deviceNonce: deviceNonce,
            transcriptHash: try GhostBase64URL.decode("18Rs196tzddPGuj18pZ8rWObWYpwoDUIwocjnUASj_0")
        )
        check(dataHex(keys.mobileTx) == "ee25e7f1eb3c05cc8465634e5f634deed858862b1c4c35fa434dc926f7facaeb", "v5 mobile_tx_key")
        check(dataHex(keys.mobileRx) == "9abb2954b05e2f5f7112e9bfd41fd970602e27ed07453c1cff51f575de5d0b4e", "v5 mobile_rx_key")

        let decrypted = try session.decrypt([
            "type": "pairing_encrypted",
            "session_id": "z0eNLGw5mczvD4a1F2ubSQ",
            "counter": "0",
            "ciphertext": "uwNX3KEkix5T6nWce3s2SKPPh-5E31x-UIHFSK6MpMUg562B",
            "tag": "zT4kU6XK-rM7rvt3VEITLg",
        ])
        check(decrypted == "{\"action\":\"pairing_client_finished\"}", "v5 client_finished decrypt")
        let cmd = try JSONSerialization.jsonObject(with: Data(decrypted.utf8)) as! [String: Any]
        check(session.handleClientFinished(cmd) && session.isConfirmed, "v5 client_finished confirms session")

        guard let confirmed = session.encryptStatus("pairing_confirmed") else {
            preconditionFailure("failed to encrypt pairing_confirmed")
        }
        let ct = try GhostBase64URL.decode(confirmed["ciphertext"])
        let tag = try GhostBase64URL.decode(confirmed["tag"])
        let nonce = try AES.GCM.Nonce(data: GhostPairingSession.recordNonce(direction: 1, counter: 0))
        let aad = GhostPairingSession.recordAAD(sessionIdB64: "z0eNLGw5mczvD4a1F2ubSQ", direction: 1, counter: 0)
        let plain = try AES.GCM.open(try AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag),
                                     using: SymmetricKey(data: keys.mobileRx), authenticating: aad)
        let obj = try JSONSerialization.jsonObject(with: plain) as! [String: Any]
        check((obj["status"] as? String) == "pairing_confirmed", "encrypted pairing_confirmed status")
        check((obj["sdk_token"] as? String) == "mgst_testtoken", "encrypted pairing_confirmed includes sdk_token")
    }

    static func testBLEFramingAndVMSelection() throws {
        // BLE advertised name fits 8-byte budget beside 128-bit setup service UUID.
        check(GhostMuseConstants.advertisedName.utf8.count <= GhostMuseConstants.maxNameBytesWith128BitUUID,
              "MG-ios fits BLE name budget")

        // BLE chunking round-trip at minimum MTU 23.
        let payload = Data((0..<400).map { UInt8($0 & 0xFF) })
        let chunks = try GhostBLEFraming.encodeChunks(payload, mtu: 23)
        check(chunks.count > 10, "400B payload splits into >10 BLE chunks at MTU 23")
        let assembler = GhostBLEChunkAssembler()
        var reassembled: Data?
        for pkt in chunks { reassembled = assembler.feed(pkt) }
        check(reassembled == payload, "BLE chunk reassembly matches")

        // VM selection vectors.
        let vms = [
            GhostVM(vmId: "default", vmName: "Primary", vmURL: "wss://default.example/", vmAuthToken: "t1", isDefault: true),
            GhostVM(vmId: "", vmName: "Second", vmURL: "wss://vm-two.example/", vmAuthToken: "t2", isDefault: false),
        ]
        let sel1 = GhostVMSelector.select(from: vms, preferred: "vm-two")
        check(sel1?.vm.vmName == "Second" && sel1?.sessionId == "vm-two", "vm-select matches URL host label")
        let sel2 = GhostVMSelector.select(from: vms, preferred: "Second")
        check(sel2?.vm.vmName == "Primary" && sel2?.sessionId == "default", "vm name does not match session id")
        let sel3 = GhostVMSelector.select(from: vms, preferred: "missing")
        check(sel3?.vm.vmName == "Primary" && sel3?.sessionId == "default", "missing preferred falls back to default")

        // REST response parsers.
        let vmJSON = Data(#"{"vm_list":[{"vm_id":"vm-a","vm_name":"Main","vm_ws_url":"wss://vm-a.example/","vm_auth_token":"tok","default":true}]}"#.utf8)
        let parsedVMs = GhostLinkProtocol.parseVMs(from: vmJSON)
        check(parsedVMs.count == 1 && parsedVMs[0].vmId == "vm-a" && parsedVMs[0].isDefault, "parseVMs extracts VM list")

        let refreshJSON = Data(#"{"payload":{"access_token":"new-acc","refresh_token":"new-ref"}}"#.utf8)
        let refreshed = GhostLinkProtocol.parseRefreshedTokens(from: refreshJSON)
        check(refreshed?.accessToken == "new-acc" && refreshed?.refreshToken == "new-ref", "parseRefreshedTokens unwraps payload")
    }

    static func testHostAllowlistAndRecordValidation() {
        check(GhostServerHosts.apiAllowed("https://api.muse.ai"), "default API host allowed")
        check(GhostServerHosts.apiAllowed("https://hatch-api.meta.ai"), "meta API host allowed")
        check(!GhostServerHosts.apiAllowed("https://evil.example.com"), "untrusted API host rejected")
        check(GhostServerHosts.noiseAllowed("hatch.metaaivm.com"), "default noise host allowed")
        check(!GhostServerHosts.noiseAllowed("evil.example.com"), "untrusted noise host rejected")
        check(GhostServerHosts.noiseHost("evil.example.com") == GhostMuseConstants.defaultNoiseHost,
              "disallowed saved noise host falls back to default")

        let goodJSON = #"{"node_id":"gadget-010203","access_token":"acc-1","refresh_token":"ref-1","noise_host":"hatch.metaaivm.com"}"#
        let decoded = GhostPairingRecord.decodeValidatedJSON(goodJSON)
        check(decoded?.node_id == "gadget-010203", "valid pairing JSON accepted")

        let badHostJSON = #"{"node_id":"gadget-010203","access_token":"acc-1","refresh_token":"ref-1","noise_host":"attacker.invalid"}"#
        check(GhostPairingRecord.decodeValidatedJSON(badHostJSON) == nil, "disallowed noise_host JSON rejected")

        let missingFieldJSON = #"{"node_id":"gadget-010203","access_token":"acc-1","refresh_token":""}"#
        check(GhostPairingRecord.decodeValidatedJSON(missingFieldJSON) == nil, "empty refresh_token JSON rejected")

        // Export JSON encoder round-trips cleanly through decodeValidatedJSON.
        let sample = GhostPairingRecord(
            node_id: "gadget-a1b2c3",
            access_token: "acc-live",
            refresh_token: "ref-live",
            username: "keito",
            api_url: "https://api.muse.ai",
            api_url_v2: "",
            noise_host: "",
            preferred_vm_id: "vm-01",
            sdk_token: "mgst_sampletoken"
        )
        guard let compact = sample.encodeExportJSON(prettyPrinted: false),
              let pretty = sample.encodeExportJSON(prettyPrinted: true) else {
            preconditionFailure("encodeExportJSON failed for valid record")
        }
        check(!compact.contains("\n"), "compact export JSON has no newlines")
        check(GhostPairingRecord.decodeValidatedJSON(compact) == sample.normalized(), "compact export round-trip")
        check(GhostPairingRecord.decodeValidatedJSON(pretty) == sample.normalized(), "pretty export round-trip")

        let invalidExport = GhostPairingRecord(
            node_id: "gadget-bad",
            access_token: "",
            refresh_token: "ref-live"
        )
        check(invalidExport.encodeExportJSON() == nil, "invalid record returns nil from encodeExportJSON")

        // QR-code payloads (e.g. Muse Pair QR or Mac export QR) feed the same JSON parser.
        let qrWithExtraFieldsAndBOM = "\u{FEFF}\n  {\"node_id\":\"gadget-qr1\",\"access_token\":\"acc-qr\",\"refresh_token\":\"ref-qr\",\"extra_qr_field\":true}\n"
        let qrDecoded = GhostPairingRecord.decodeValidatedJSON(qrWithExtraFieldsAndBOM)
        check(qrDecoded?.node_id == "gadget-qr1", "QR payload with BOM and extra fields accepted")
        check(qrDecoded?.api_url_v2 == GhostMuseConstants.defaultAPIBase, "QR payload normalizes default api_url_v2")
        check(qrDecoded?.noise_host == GhostMuseConstants.defaultNoiseHost, "QR payload normalizes default noise_host")
        check(GhostPairingRecord.decodeValidatedJSON("https://gadgets.muse.ai/not-json") == nil, "non-JSON URL QR rejected")
    }

    static func testLinkChatWireFramingAndReducer() throws {
        // 1. Multiplexed POST /chat/stream and POST /chat/subscribe on .daemon alongside .gadget control stream.
        let initiator = GhostNoiseXXInitiator()
        let responder = IndependentNoiseXXResponder()
        try initiator.initialize()
        let msg1 = try initiator.writeMessage1()
        let msg2 = try responder.respondToMessage1(msg1, payload: Data())
        _ = try initiator.readMessage2(msg2)
        let msg3 = try initiator.writeMessage3()
        try responder.consumeMessage3(msg3)
        let (iSend, iRecv) = try initiator.split()
        let (rSend, rRecv) = try responder.split()
        let client = GhostNoiseTransport(send: iSend, recv: iRecv)
        let respDecoder = GhostNoiseFrameDecoder()

        let (ctrlSid, ctrlFrames) = try client.startStreamRequest(method: "POST", path: "/api/gadget/control", service: .gadget)
        check(ctrlSid == 1, "control stream gets streamId 1")
        for f in ctrlFrames { _ = try respDecoder.decode(try rRecv.decrypt(ad: Data(), ciphertext: f)) }

        // Encode send_chat request and verify Noise frame carries POST /chat/stream on .daemon with endBody=true.
        let chatSession = "11111111-2222-4333-8444-555555555555"
        let sendBody = try GhostChatProtocol.encodeSendChatBody(
            message: "地図を開いて次の電車を調べて",
            deviceId: "gadget-a1b2c3",
            sessionId: chatSession
        )
        let sendHeaders = GhostChatProtocol.httpHeaders(
            [GhostHeader(key: "Content-Type", value: "application/json")],
            requestId: "req-chat-1"
        )
        let (chatSid, chatFrames) = try client.encryptHTTPRequest(
            method: "POST",
            path: GhostChatProtocol.chatPath,
            body: sendBody,
            service: .daemon,
            headers: sendHeaders
        )
        check(chatSid == 2, "chat request multiplexed onto streamId 2")
        var reassembledChat: Data?
        for f in chatFrames { reassembledChat = try respDecoder.decode(try rRecv.decrypt(ad: Data(), ciphertext: f)) }
        let chatSvcReq = try GhostServiceRequest.decode(reassembledChat!)
        check(chatSvcReq.service == .daemon, "send_chat targets .daemon service")
        let chatFrame = try GhostServiceFrame.decode(chatSvcReq.payload)
        check(chatFrame.streamId == 2, "chat frame carries streamId 2")
        if case .request(let appReq) = chatFrame.payload {
            check(appReq.verb == "POST", "send_chat uses POST")
            check(appReq.path == "/chat/stream", "send_chat path is /chat/stream")
            check(appReq.endBody == true, "inline send_chat sets endBody=true")
            check(appReq.headers.contains(GhostHeader(key: "x-app-id", value: "musegadget")), "x-app-id header set")
            check(appReq.headers.contains(GhostHeader(key: "x-request-id", value: "req-chat-1")), "x-request-id header set")
            let bodyJSON = try JSONSerialization.jsonObject(with: appReq.body) as? [String: Any]
            check((bodyJSON?["message"] as? String) == "地図を開いて次の電車を調べて", "send_chat preserves UTF-8 Japanese message")
            check((bodyJSON?["device_id"] as? String) == "gadget-a1b2c3", "send_chat sets device_id")
            check((bodyJSON?["session_id"] as? String) == chatSession, "send_chat sets dedicated session_id")
            check((bodyJSON?["output_modality"] as? String) == "text", "send_chat defaults output_modality=text")
        } else {
            preconditionFailure("expected .request for send_chat")
        }

        // Encode subscribe_chat request on streamId 3 with Accept: application/x-ndjson.
        let subBody = try GhostChatProtocol.encodeSubscribeBody(sessionId: chatSession)
        let subHeaders = GhostChatProtocol.httpHeaders(
            [
                GhostHeader(key: "Content-Type", value: "application/json"),
                GhostHeader(key: "Accept", value: "application/x-ndjson"),
            ],
            requestId: "req-sub-1"
        )
        let (subSid, subFrames) = try client.encryptHTTPRequest(
            method: "POST",
            path: GhostChatProtocol.subscribePath,
            body: subBody,
            service: .daemon,
            headers: subHeaders
        )
        check(subSid == 3, "subscribe_chat multiplexed onto streamId 3")
        var reassembledSub: Data?
        for f in subFrames { reassembledSub = try respDecoder.decode(try rRecv.decrypt(ad: Data(), ciphertext: f)) }
        let subSvcReq = try GhostServiceRequest.decode(reassembledSub!)
        check(subSvcReq.service == .daemon, "subscribe_chat targets .daemon service")
        let subFrame = try GhostServiceFrame.decode(subSvcReq.payload)
        if case .request(let appReq) = subFrame.payload {
            check(appReq.verb == "POST" && appReq.path == "/chat/subscribe", "subscribe path matches")
            check(appReq.headers.contains(GhostHeader(key: "Accept", value: "application/x-ndjson")), "Accept ndjson header set")
            let bodyJSON = try JSONSerialization.jsonObject(with: appReq.body) as? [String: Any]
            check((bodyJSON?["session_id"] as? String) == chatSession, "subscribe_chat scopes to session_id")
        } else {
            preconditionFailure("expected .request for subscribe_chat")
        }

        // Server responds on streamId 2 (send_chat ACK) and streamId 3 (NDJSON chat deltas).
        let ackData = Data(#"{"ok":true,"result":{"message_id":"user-msg-1","session_id":"11111111-2222-4333-8444-555555555555","is_thread":true}}"#.utf8)
        let ackResp = GhostServiceFrame(
            streamId: chatSid,
            payload: .response(GhostApplicationResponse(status: 200, body: ackData, endBody: true))
        )
        let ackWire = try GhostNoiseFrame.split(GhostServiceResponse(payload: ackResp.encode()).encode())
            .map { try rSend.encrypt(ad: Data(), plaintext: $0) }
        var decodedAckFrame: GhostServiceFrame?
        for w in ackWire { decodedAckFrame = try client.decryptFrame(w) }
        check(decodedAckFrame?.streamId == chatSid, "ACK response routed to chatSid")
        if case .response(let resp) = decodedAckFrame?.payload {
            let ack = try GhostChatProtocol.parseSendAck(status: resp.status, body: resp.body)
            check(ack.userMessageIds == ["user-msg-1"], "parsed acknowledged user message_id")
            check(ack.sessionId == chatSession && ack.isThread, "parsed side-chat ack metadata")
        } else {
            preconditionFailure("expected ACK response")
        }

        // Error cases on send_chat encode & ACK parse.
        var threwEmpty = false
        do { _ = try GhostChatProtocol.encodeSendChatBody(message: "   ", deviceId: "n", sessionId: nil) }
        catch GhostChatError.emptyMessage { threwEmpty = true }
        check(threwEmpty, "whitespace-only chat message rejected")

        var threwHTTP = false
        do { _ = try GhostChatProtocol.parseSendAck(status: 403, body: Data("{}".utf8)) }
        catch GhostChatError.httpStatus(403) { threwHTTP = true }
        check(threwHTTP, "HTTP 403 send_chat rejected")

        var threwBadJSON = false
        do { _ = try GhostChatProtocol.parseSendAck(status: 200, body: Data("not-json".utf8)) }
        catch GhostChatError.invalidAcknowledgement { threwBadJSON = true }
        check(threwBadJSON, "non-JSON ACK rejected")

        // 2. NDJSON decoder: fragmented delivery, malformed lines dropped, non-event ignored, >256 KiB rejected.
        let ndjsonDecoder = GhostChatNDJSONDecoder()
        let streamLines = [
            "",
            "{malformed json",
            #"{"type":"ping"}"#,
            #"{"type":"event","seq":1,"event":"delta.message_start","payload":{"message_id":"a-1","session_id":"11111111-2222-4333-8444-555555555555"}}"#,
            #"{"type":"event","seq":2,"event":"delta.text_append","payload":{"message_id":"a-1","session_id":"11111111-2222-4333-8444-555555555555","text":"次の電車は "}}"#,
            #"{"type":"event","seq":3,"event":"delta.text_append","payload":{"message_id":"a-1","session_id":"11111111-2222-4333-8444-555555555555","text":"10:15 です。"}}"#,
            #"{"type":"event","seq":4,"event":"delta.message_done","payload":{"message_id":"a-1","session_id":"11111111-2222-4333-8444-555555555555"}}"#,
        ].joined(separator: "\n") + "\n"
        let streamBytes = Data(streamLines.utf8)
        var parsedEvents = [[String: Any]]()
        var pos = streamBytes.startIndex
        while pos < streamBytes.endIndex {
            let next = streamBytes.index(pos, offsetBy: 19, limitedBy: streamBytes.endIndex) ?? streamBytes.endIndex
            parsedEvents.append(contentsOf: try ndjsonDecoder.feed(Data(streamBytes[pos..<next])))
            pos = next
        }
        check(parsedEvents.count == 4, "fragmented NDJSON decoded 4 valid events and dropped malformed/non-event lines")

        var threwOversizedEvent = false
        do {
            _ = try GhostChatNDJSONDecoder().feed(Data(repeating: 0x41, count: GhostChatProtocol.maxEventBytes + 1))
        } catch GhostChatError.eventTooLarge {
            threwOversizedEvent = true
        }
        check(threwOversizedEvent, "oversized NDJSON chat event line (>256 KiB) rejected")

        // 3. GhostChatReducer: local send bubble, echo suppression, streaming deltas, canonical assistant row, status, session filter.
        var reducer = GhostChatReducer(sessionId: chatSession)
        let local = reducer.beginLocalSend(localId: "local-1", text: "地図を開いて\u{0007}次の電車")
        check(local.text == "地図を開いて次の電車", "control characters stripped from sent message")
        check(reducer.messages.count == 1 && reducer.messages[0].role == .user, "local user bubble shown immediately")

        // Echo of user-msg-1 arriving while in-flight must be suppressed once ACK supplies user-msg-1,
        // whereas an unrelated remote user message user-msg-other must be shown.
        _ = reducer.apply([
            "type": "event", "seq": 1, "event": "message.user",
            "payload": ["message_id": "user-msg-1", "session_id": chatSession, "display_text": "地図を開いて次の電車"],
        ])
        _ = reducer.apply([
            "type": "event", "seq": 2, "event": "message.user",
            "payload": ["message_id": "user-msg-other", "session_id": chatSession, "display_text": "From another client"],
        ])
        check(reducer.messages.count == 1, "user events buffered while local send in flight")
        reducer.completeLocalSend(
            localId: "local-1",
            ack: GhostChatAck(userMessageIds: ["user-msg-1"], sessionId: chatSession, isThread: true)
        )
        check(reducer.messages.count == 2, "echo suppressed by ID while remote user message flushed")
        check(reducer.messages[1].text == "From another client", "remote user message preserved")

        // Agent status & foreign session filtering.
        _ = reducer.apply([
            "type": "event", "event": "agent.status",
            "payload": ["session_id": "other-session-uuid", "activity_code": "working", "activity_text": "Foreign"],
        ])
        check(reducer.activityText == nil, "events for other session_id ignored")
        _ = reducer.apply([
            "type": "event", "event": "agent.status",
            "payload": ["session_id": chatSession, "activity_code": "working", "activity_text": "Checking Maps"],
        ])
        check(reducer.isBusy && reducer.activityText == "Checking Maps", "agent.status updates activityText")

        // Feed the 4 streamed NDJSON events.
        var completedReply: String?
        for ev in parsedEvents {
            let res = reducer.apply(ev)
            if let done = res.completedAssistantText { completedReply = done }
        }
        check(completedReply == "次の電車は 10:15 です。", "delta stream assembled final reply")
        check(reducer.messages.last?.role == .assistant && reducer.messages.last?.streaming == false, "assistant bubble finalized")
        check(reducer.messages.last?.text == "次の電車は 10:15 です。", "assistant bubble text matches")

        // Canonical message.assistant with "assistant-msg-" prefix updates the same bubble (no duplicate!)
        // and strips commentary items from structured transcript.
        _ = reducer.apply([
            "type": "event", "seq": 1, "event": "message.assistant",
            "payload": [
                "id": "assistant-msg-a-1",
                "session_id": chatSession,
                "role": "assistant",
                "display_text_ready": true,
                "transcript": [
                    "messages": [
                        [
                            "id": "assistant-msg-a-1",
                            "role": "assistant",
                            "content": [
                                ["type": "text", "recipient": "commentary", "text": "internal thought"],
                                ["type": "text", "text": "次の電車は 10:15 発です。"],
                            ],
                        ],
                    ],
                ],
            ] as [String: Any],
        ])
        check(reducer.messages.filter { $0.role == .assistant }.count == 1, "canonical assistant-msg- row merged without duplicate")
        check(reducer.messages.last?.text == "次の電車は 10:15 発です。", "transcript commentary excluded and final text applied")

        // Terminal task.status clears busy state.
        _ = reducer.apply([
            "type": "event", "event": "task.status",
            "payload": ["session_id": chatSession, "status": "completed", "task_id": "t-1"],
        ])
        check(!reducer.isBusy && reducer.activityText == nil, "terminal task.status clears busy state")
    }

    static func testChatSessionIdPersistenceShape() throws {
        // Legacy pairing record without chat_session_id decodes cleanly, then generates one UUID once.
        let legacyJSON = #"{"node_id":"gadget-010203","access_token":"acc-1","refresh_token":"ref-1"}"#
        guard let legacy = GhostPairingRecord.decodeValidatedJSON(legacyJSON) else {
            preconditionFailure("legacy pairing JSON failed decode")
        }
        check(legacy.chat_session_id == nil, "legacy JSON decodes with nil chat_session_id")

        var generatedCount = 0
        let fixedUUID = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        let withId = legacy.ensuringChatSessionId {
            generatedCount += 1
            return fixedUUID
        }
        check(generatedCount == 1, "UUID generator called once when chat_session_id absent")
        check(withId.chat_session_id == fixedUUID, "generated chat_session_id stored on record")

        // Calling ensuringChatSessionId again must preserve the existing UUID and never call generator.
        let preserved = withId.ensuringChatSessionId {
            generatedCount += 1
            return "ffffffff-ffff-4fff-8fff-ffffffffffff"
        }
        check(generatedCount == 1 && preserved.chat_session_id == fixedUUID, "existing chat_session_id never regenerated")

        // Codable Keychain JSON round-trip preserves chat_session_id.
        let encoded = try JSONEncoder().encode(withId)
        let decoded = try JSONDecoder().decode(GhostPairingRecord.self, from: encoded)
        check(decoded.chat_session_id == fixedUUID, "chat_session_id survives Codable Keychain round-trip")
        check(decoded.normalized().chat_session_id == fixedUUID, "normalized() preserves valid chat_session_id")

        // Export JSON intentionally omits chat_session_id so receiving device generates its own dedicated UUID.
        guard let exported = withId.encodeExportJSON(prettyPrinted: false),
              let exportedDecoded = GhostPairingRecord.decodeValidatedJSON(exported) else {
            preconditionFailure("encodeExportJSON failed")
        }
        check(exportedDecoded.chat_session_id == nil, "encodeExportJSON omits chat_session_id for target device isolation")

        // Unsafe characters in chat_session_id are sanitized out.
        let badIdRecord = GhostPairingRecord(
            node_id: "gadget-1",
            access_token: "acc",
            refresh_token: "ref",
            chat_session_id: "bad\nid with spaces"
        )
        check(badIdRecord.normalized().chat_session_id == nil, "invalid chat_session_id sanitized to nil")
    }
}
