// MuseGhost: Noise XX WebSocket session for /api/gadget/control and multiplexed
// Link chat (/chat/stream, /chat/subscribe).
//
// Ported and adapted from notef-neighbor/musedive-iphone
// (Sources/Device/MuseBridge.swift, Copyright 2026 notef, Apache-2.0),
// and the Muse Gadget SDK (linux/src/musegadget/muse_api.py and link_client.py,
// commits 6a1630e and 3232ba6b1557,
// Copyright (c) Meta Platforms, Inc. and affiliates, Apache-2.0).
// Modified for MuseGhost. See NOTICE.

import Foundation

/// Identity and command registration profile supplied to `GhostLink` / `GhostNoiseSession`.
/// Shared by both iPhone (`GhostLinkProfile.iPhone`) and Mac (`GhostLinkProfile.mac`).
struct GhostLinkProfile {
    let displayName: String
    let modelId: String
    let platform: String
    let version: String
    let userAgent: String
    let keychainService: String
    let metadata: [String: String]
    let commandsV2: () -> [String: Any]

    static let unconfigured = GhostLinkProfile(
        displayName: GhostLinkProtocol.displayName,
        modelId: GhostLinkProtocol.modelId,
        platform: "linux",
        version: GhostLinkProtocol.version,
        userAgent: GhostLinkProtocol.userAgent,
        keychainService: GhostPairingStore.defaultService,
        metadata: ["model_name": GhostLinkProtocol.displayName],
        commandsV2: { [:] }
    )

    /// iPhone gadget registration profile declaring strictly the `GhostCommand` set.
    static let iPhone = GhostLinkProfile(
        displayName: GhostLinkProtocol.displayName,
        modelId: GhostLinkProtocol.modelId,
        platform: "linux",
        version: GhostLinkProtocol.version,
        userAgent: GhostLinkProtocol.userAgent,
        keychainService: GhostPairingStore.defaultService,
        metadata: ["model_name": GhostLinkProtocol.displayName],
        commandsV2: { GhostCommand.commandsV2 }
    )

    /// Ephemeral iPhone registration profile used by the Mac app's "Export iPhone Pairing JSON"
    /// helper. Identical on the wire to `.iPhone`, with an empty `keychainService` so it never
    /// targets Keychain storage.
    static let iPhoneExport = GhostLinkProfile(
        displayName: GhostLinkProtocol.displayName,
        modelId: GhostLinkProtocol.modelId,
        platform: "linux",
        version: GhostLinkProtocol.version,
        userAgent: GhostLinkProtocol.userAgent,
        keychainService: "",
        metadata: ["model_name": GhostLinkProtocol.displayName],
        commandsV2: { GhostCommand.commandsV2 }
    )
}

/// Wire-level protocol builders and parsers for the Muse Gadget control stream.
enum GhostLinkProtocol {
    static let displayName = "MuseGhost iPhone"
    static let modelId = "museghost-iphone"
    static let version = "1.0.0"
    static let userAgent = "museghost-ios/" + version

    /// Default iPhone `link.register` request declaring strictly the `GhostCommand` set.
    static func registerMessage(id: String, nodeId: String) -> [String: Any] {
        registerMessage(id: id, nodeId: nodeId, profile: .iPhone)
    }

    /// `link.register` request declaring strictly the profile's command set and nothing more.
    static func registerMessage(id: String, nodeId: String, profile: GhostLinkProfile) -> [String: Any] {
        [
            "type": "req",
            "id": id,
            "method": "link.register",
            "params": [
                "node_id": nodeId,
                "display_name": profile.displayName,
                "platform": profile.platform,
                "version": profile.version,
                "device_family": "gadget",
                "model_id": profile.modelId,
                "metadata": profile.metadata,
                "is_wakeup_supported": false,
                "commands_v2": profile.commandsV2(),
            ] as [String: Any],
        ]
    }

    /// Encodes a `link.result` message within the 256 KiB control-frame budget.
    /// If an inline JPEG (top-level or nested inside a batch/task screen) pushes
    /// the payload over budget, omits `jpeg_base64` and retries.
    static func encodeResultWithinBudget(_ result: [String: Any]) throws -> Data {
        let encoded = try GhostControlFraming.encode(result)
        if encoded.count <= GhostControlFraming.maxControlMessageBytes {
            return encoded
        }
        var trimmed = result
        if var payload = trimmed["payload"] as? [String: Any] {
            var changed = false
            if payload["jpeg_base64"] != nil {
                payload.removeValue(forKey: "jpeg_base64")
                payload["image_omitted"] = "exceeded_256kb_budget"
                changed = true
            }
            if var screen = payload["screen"] as? [String: Any], screen["jpeg_base64"] != nil {
                screen.removeValue(forKey: "jpeg_base64")
                screen["image_omitted"] = "exceeded_256kb_budget"
                payload["screen"] = screen
                changed = true
            }
            if var results = payload["results"] as? [[String: Any]] {
                for index in results.indices {
                    if var screen = results[index]["screen"] as? [String: Any], screen["jpeg_base64"] != nil {
                        screen.removeValue(forKey: "jpeg_base64")
                        screen["image_omitted"] = "exceeded_256kb_budget"
                        results[index]["screen"] = screen
                        changed = true
                    }
                }
                if changed { payload["results"] = results }
            }
            if changed {
                trimmed["payload"] = payload
                let retry = try GhostControlFraming.encode(trimmed)
                if retry.count <= GhostControlFraming.maxControlMessageBytes {
                    return retry
                }
            }
        }
        let id = (result["id"] as? String) ?? ""
        return try GhostControlFraming.encode([
            "method": "link.result",
            "id": id,
            "ok": false,
            "error": "result exceeded 256 KiB control frame limit",
        ])
    }

    static func parseVMs(from data: Data) -> [GhostVM] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = json["vm_list"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { entry in
            let vmURL = (entry["vm_ws_url"] as? String) ?? (entry["vm_url"] as? String) ?? ""
            let token = (entry["vm_auth_token"] as? String) ?? ""
            guard !vmURL.isEmpty, !token.isEmpty else { return nil }
            return GhostVM(
                vmId: (entry["vm_id"] as? String) ?? "",
                vmName: (entry["vm_name"] as? String) ?? "",
                vmURL: vmURL,
                vmAuthToken: token,
                isDefault: (entry["default"] as? Bool) ?? false
            )
        }
    }

    static func parseRefreshedTokens(from data: Data) -> (accessToken: String, refreshToken: String)? {
        guard var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        if let payload = obj["payload"] as? [String: Any] { obj = payload }
        guard let access = obj["access_token"] as? String, !access.isEmpty,
              let refresh = obj["refresh_token"] as? String, !refresh.isEmpty else {
            return nil
        }
        return (access, refresh)
    }
}

/// Active Noise XX WebSocket session to `wss://<noise_host>/v1/noise` carrying
/// the `POST /api/gadget/control` stream and multiplexed Link chat streams
/// (`POST /chat/stream` and `POST /chat/subscribe` on `.daemon`).
@MainActor
final class GhostNoiseSession {
    enum Outcome: Equatable {
        case closed(String)
        case authRejected
        case forbidden
        case unpaired
    }

    enum ChatSubscriptionOutcome: Equatable, Sendable {
        case ended
        case notFound
        case httpError(Int32)
        case reset(String)
        case cancelled
        case closed
    }

    @MainActor
    private final class PendingHTTPRequest {
        var status: Int32 = 0
        var body = Data()
        var continuation: CheckedContinuation<(Int32, Data), Error>?
        private(set) var finished = false

        func finish(_ result: Result<(Int32, Data), Error>) {
            guard !finished else { return }
            finished = true
            let cont = continuation
            continuation = nil
            cont?.resume(with: result)
        }

        func onFrame(_ frame: GhostServiceFrame) {
            guard !finished else { return }
            switch frame.payload {
            case .reset(let reset):
                finish(.failure(GhostChatError.streamReset(reset.reason)))
            case .response(let resp):
                guard status == 0, (100...599).contains(resp.status) else {
                    finish(.failure(GhostChatError.invalidAcknowledgement))
                    return
                }
                status = resp.status
                append(resp.body, endBody: resp.endBody)
            case .bodyChunk(let chunk):
                guard status != 0 else {
                    finish(.failure(GhostChatError.invalidAcknowledgement))
                    return
                }
                append(chunk.data, endBody: chunk.endBody)
            case .request, nil:
                break
            }
        }

        private func append(_ data: Data, endBody: Bool) {
            if body.count + data.count > GhostChatProtocol.maxResponseBytes {
                finish(.failure(GhostChatError.responseTooLarge))
                return
            }
            body.append(data)
            if endBody {
                finish(.success((status, body)))
            }
        }
    }

    @MainActor
    private final class ActiveChatStream {
        private let decoder = GhostChatNDJSONDecoder()
        private let onOpened: @MainActor () -> Void
        private let onEvent: @MainActor ([String: Any]) -> Void
        var continuation: CheckedContinuation<ChatSubscriptionOutcome, Never>?
        private var opened = false
        private(set) var finished = false

        init(
            onOpened: @escaping @MainActor () -> Void,
            onEvent: @escaping @MainActor ([String: Any]) -> Void
        ) {
            self.onOpened = onOpened
            self.onEvent = onEvent
        }

        func finish(_ outcome: ChatSubscriptionOutcome) {
            guard !finished else { return }
            finished = true
            let cont = continuation
            continuation = nil
            cont?.resume(returning: outcome)
        }

        /// Returns false when a framing/size error requires resetting this stream.
        func onFrame(_ frame: GhostServiceFrame) -> Bool {
            guard !finished else { return true }
            switch frame.payload {
            case .reset(let reset):
                finish(.reset(reset.reason))
                return true
            case .response(let resp):
                if resp.status == 404 {
                    finish(.notFound)
                    return true
                }
                guard (200..<300).contains(resp.status) else {
                    finish(.httpError(resp.status))
                    return true
                }
                opened = true
                onOpened()
                return consume(resp.body, endBody: resp.endBody)
            case .bodyChunk(let chunk):
                guard opened else {
                    finish(.reset("response body before headers"))
                    return false
                }
                return consume(chunk.data, endBody: chunk.endBody)
            case .request, nil:
                return true
            }
        }

        private func consume(_ data: Data, endBody: Bool) -> Bool {
            if !data.isEmpty {
                do {
                    let events = try decoder.feed(data)
                    for event in events {
                        guard !finished else { return true }
                        onEvent(event)
                    }
                } catch {
                    finish(.reset("chat event framing error"))
                    return false
                }
            }
            if endBody {
                for event in decoder.finish() {
                    guard !finished else { return true }
                    onEvent(event)
                }
                finish(.ended)
            }
            return true
        }
    }

    private let noiseHost: String
    private let vmId: String
    private let vmAuthToken: String
    private let nodeId: String
    private let profile: GhostLinkProfile
    private let onRegistered: @MainActor () -> Void
    private let onInvoke: @MainActor ([String: Any]) async -> [String: Any]?

    private var ws: URLSessionWebSocketTask?
    private var transport: GhostNoiseTransport?
    private var transportReady = false
    private var controlStreamId: Int64 = 0
    private var registerId = ""
    private var controlDecoder = GhostControlDecoder()
    private var pingTask: Task<Void, Never>?
    private var invokeTasks = [UUID: Task<Void, Never>]()
    private var pendingRequests = [Int64: PendingHTTPRequest]()
    private var activeChatStreams = [Int64: ActiveChatStream]()
    private var outboundQueue = [Data]()
    private var drainTask: Task<Void, Never>?
    private var closed = false

    init(
        noiseHost: String,
        vmId: String,
        vmAuthToken: String,
        nodeId: String,
        profile: GhostLinkProfile = .unconfigured,
        onRegistered: @escaping @MainActor () -> Void,
        onInvoke: @escaping @MainActor ([String: Any]) async -> [String: Any]?
    ) {
        self.noiseHost = noiseHost
        self.vmId = vmId
        self.vmAuthToken = vmAuthToken
        self.nodeId = nodeId
        self.profile = profile
        self.onRegistered = onRegistered
        self.onInvoke = onInvoke
    }

    func close() {
        closed = true
        transportReady = false
        pingTask?.cancel()
        pingTask = nil
        drainTask?.cancel()
        drainTask = nil
        outboundQueue.removeAll()
        for (_, task) in invokeTasks { task.cancel() }
        invokeTasks.removeAll()
        let requests = pendingRequests
        pendingRequests.removeAll()
        for (_, req) in requests {
            req.finish(.failure(GhostChatError.notConnected))
        }
        let streams = activeChatStreams
        activeChatStreams.removeAll()
        for (_, stream) in streams {
            stream.finish(.closed)
        }
        ws?.cancel(with: .normalClosure, reason: nil)
        ws = nil
        transport = nil
    }

    /// Posts a user text message to Muse (`POST /chat/stream` on `.daemon`)
    /// attributed to this device (`device_id: nodeId`) and targeting `sessionId`.
    func sendChat(
        message: String,
        sessionId: String?,
        outputModality: String = "text",
        timeoutSeconds: Double = 60
    ) async throws -> GhostChatAck {
        guard !closed, transportReady, let transport else {
            throw GhostChatError.notConnected
        }
        let body = try GhostChatProtocol.encodeSendChatBody(
            message: message,
            deviceId: nodeId,
            sessionId: sessionId,
            outputModality: outputModality
        )
        let headers = GhostChatProtocol.httpHeaders([
            GhostHeader(key: "Content-Type", value: "application/json"),
        ])

        let streamId: Int64
        var allFrames = [Data]()
        do {
            if body.count <= GhostChatProtocol.maxInlineRequestBytes {
                let encrypted = try transport.encryptHTTPRequest(
                    method: "POST",
                    path: GhostChatProtocol.chatPath,
                    body: body,
                    service: .daemon,
                    headers: headers
                )
                streamId = encrypted.streamId
                allFrames = encrypted.frames
            } else {
                let opened = try transport.startStreamRequest(
                    method: "POST",
                    path: GhostChatProtocol.chatPath,
                    service: .daemon,
                    headers: headers
                )
                streamId = opened.streamId
                allFrames.append(contentsOf: opened.frames)
                var offset = body.startIndex
                while offset < body.endIndex {
                    let end = body.index(offset, offsetBy: GhostChatProtocol.requestChunkBytes, limitedBy: body.endIndex) ?? body.endIndex
                    let chunk = Data(body[offset..<end])
                    let chunkFrames = try transport.encryptBodyChunk(
                        streamId: streamId,
                        data: chunk,
                        service: .daemon,
                        endBody: end == body.endIndex
                    )
                    allFrames.append(contentsOf: chunkFrames)
                    offset = end
                }
            }
        } catch {
            ws?.cancel(with: .protocolError, reason: nil)
            throw GhostChatError.notConnected
        }

        let pending = PendingHTTPRequest()
        pendingRequests[streamId] = pending
        enqueueWireFrames(allFrames)

        let timeoutTask = Task { @MainActor [weak self, weak pending] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled, let pending, !pending.finished else { return }
            self?.pendingRequests.removeValue(forKey: streamId)
            self?.sendReset(streamId: streamId, service: .daemon, reason: "request timeout")
            pending.finish(.failure(GhostChatError.timeout))
        }
        defer { timeoutTask.cancel() }

        let (status, responseBody): (Int32, Data) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                if pending.finished {
                    cont.resume(throwing: GhostChatError.notConnected)
                } else {
                    pending.continuation = cont
                }
            }
        } onCancel: {
            Task { @MainActor [weak self, weak pending] in
                guard let pending, !pending.finished else { return }
                self?.pendingRequests.removeValue(forKey: streamId)
                self?.sendReset(streamId: streamId, service: .daemon, reason: "request cancelled")
                pending.finish(.failure(CancellationError()))
            }
        }
        pendingRequests.removeValue(forKey: streamId)
        return try GhostChatProtocol.parseSendAck(status: status, body: responseBody)
    }

    /// Subscribes to Muse's NDJSON chat event stream (`POST /chat/subscribe` on `.daemon`).
    /// Cancelling the enclosing task cleanly resets only this stream while keeping
    /// `/api/gadget/control` alive.
    func subscribeChat(
        sessionId: String?,
        onOpened: @escaping @MainActor () -> Void,
        onEvent: @escaping @MainActor ([String: Any]) -> Void
    ) async -> ChatSubscriptionOutcome {
        guard !closed, transportReady, let transport else { return .closed }
        guard let body = try? GhostChatProtocol.encodeSubscribeBody(sessionId: sessionId) else {
            return .closed
        }
        let headers = GhostChatProtocol.httpHeaders([
            GhostHeader(key: "Content-Type", value: "application/json"),
            GhostHeader(key: "Accept", value: "application/x-ndjson"),
        ])
        let streamId: Int64
        let frames: [Data]
        do {
            let encrypted = try transport.encryptHTTPRequest(
                method: "POST",
                path: GhostChatProtocol.subscribePath,
                body: body,
                service: .daemon,
                headers: headers
            )
            streamId = encrypted.streamId
            frames = encrypted.frames
        } catch {
            ws?.cancel(with: .protocolError, reason: nil)
            return .closed
        }

        let stream = ActiveChatStream(onOpened: onOpened, onEvent: onEvent)
        activeChatStreams[streamId] = stream
        enqueueWireFrames(frames)

        let outcome: ChatSubscriptionOutcome = await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                if stream.finished {
                    cont.resume(returning: .closed)
                } else {
                    stream.continuation = cont
                }
            }
        } onCancel: {
            Task { @MainActor [weak self, weak stream] in
                guard let stream, !stream.finished else { return }
                self?.activeChatStreams.removeValue(forKey: streamId)
                self?.sendReset(streamId: streamId, service: .daemon, reason: "consumer closed")
                stream.finish(.cancelled)
            }
        }
        activeChatStreams.removeValue(forKey: streamId)
        return outcome
    }

    func run() async -> Outcome {
        var comps = URLComponents()
        comps.scheme = "wss"
        comps.host = noiseHost
        comps.path = "/v1/noise"
        comps.queryItems = [URLQueryItem(name: "vm_id", value: vmId)]
        guard let url = comps.url else { return .closed("bad url") }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(vmAuthToken)", forHTTPHeaderField: "Authorization")
        req.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        let urlSession = URLSession(configuration: cfg)
        defer {
            close()
            urlSession.invalidateAndCancel()
        }

        let task = urlSession.webSocketTask(with: req)
        task.maximumMessageSize = 4 * 1024 * 1024
        self.ws = task
        task.resume()

        // 1. Noise XX handshake.
        let initiator = GhostNoiseXXInitiator()
        do {
            try initiator.initialize()
            let msg1 = try initiator.writeMessage1()
            try await task.send(.data(msg1))
            let msg2Raw = try await receiveBinary(task)
            _ = try initiator.readMessage2(msg2Raw)
            let msg3 = try initiator.writeMessage3()
            try await task.send(.data(msg3))
            let (sendState, recvState) = try initiator.split()
            self.transport = GhostNoiseTransport(send: sendState, recv: recvState)
        } catch {
            let status = (task.response as? HTTPURLResponse)?.statusCode
            if status == 401 { return .authRejected }
            if status == 403 { return .forbidden }
            return .closed("handshake failed\(status.map { " (HTTP \($0))" } ?? "")")
        }

        // 2. Open POST /api/gadget/control stream and send link.register.
        do {
            guard let transport else { return .closed("no transport") }
            let opened = try transport.startStreamRequest(
                method: "POST",
                path: "/api/gadget/control",
                service: .gadget
            )
            controlStreamId = opened.streamId
            for frame in opened.frames { try await task.send(.data(frame)) }

            registerId = UUID().uuidString.lowercased()
            let registerMsg = GhostLinkProtocol.registerMessage(id: registerId, nodeId: nodeId, profile: profile)
            let framed = try GhostControlFraming.encode(registerMsg)
            guard framed.count <= GhostControlFraming.maxControlMessageBytes else {
                return .closed("register message too large")
            }
            let wireFrames = try transport.encryptBodyChunk(
                streamId: controlStreamId,
                data: framed,
                service: .gadget,
                endBody: false
            )
            for frame in wireFrames { try await task.send(.data(frame)) }
            transportReady = true
        } catch {
            return .closed("register failed")
        }

        // 3. Keepalive ping every 20s.
        pingTask = Task { [weak task] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let task else { return }
                task.sendPing { _ in }
            }
        }

        // 4. Multiplexed Noise read loop (control stream + Link chat HTTP streams).
        while !Task.isCancelled, !closed {
            let raw: Data
            do {
                raw = try await receiveBinary(task)
            } catch {
                return .closed("connection closed")
            }
            guard let transport else { return .closed("no transport") }
            let frame: GhostServiceFrame?
            do {
                frame = try transport.decryptFrame(raw)
            } catch {
                return .closed("decrypt failed")
            }
            guard let frame else { continue }

            if frame.streamId != controlStreamId {
                if let stream = activeChatStreams[frame.streamId] {
                    let ok = stream.onFrame(frame)
                    if !ok {
                        activeChatStreams.removeValue(forKey: frame.streamId)
                        sendReset(streamId: frame.streamId, service: .daemon, reason: "chat stream error")
                    } else if stream.finished {
                        activeChatStreams.removeValue(forKey: frame.streamId)
                    }
                } else if let pending = pendingRequests[frame.streamId] {
                    pending.onFrame(frame)
                    if pending.finished {
                        pendingRequests.removeValue(forKey: frame.streamId)
                    }
                }
                continue
            }

            switch frame.payload {
            case .reset:
                return .closed("stream reset")
            case .response(let resp):
                if !(200..<300).contains(resp.status) {
                    return resp.status == 403 ? .forbidden : .closed("control HTTP \(resp.status)")
                }
                do {
                    if let outcome = try processControlBytes(resp.body) { return outcome }
                } catch {
                    return .closed("control framing error")
                }
                if resp.endBody { return .closed("control stream ended") }
            case .bodyChunk(let chunk):
                do {
                    if let outcome = try processControlBytes(chunk.data) { return outcome }
                } catch {
                    return .closed("control framing error")
                }
                if chunk.endBody { return .closed("control stream ended") }
            case .request, nil:
                break
            }
        }
        return .closed("cancelled")
    }

    private func processControlBytes(_ data: Data) throws -> Outcome? {
        let messages = try controlDecoder.feed(data)
        for msg in messages {
            if let id = msg["id"] as? String, id == registerId, msg["method"] == nil {
                if msg["error"] != nil || (msg["ok"] as? Bool) == false {
                    return .forbidden
                }
                onRegistered()
                continue
            }
            if let event = msg["event"] as? String,
               event == "link.unpaired" || event == "node.unpaired" {
                return .unpaired
            }
            if (msg["method"] as? String) == "link.invoke" || (msg["type"] as? String) == "link.invoke" {
                dispatchInvoke(msg)
            }
        }
        return nil
    }

    private func dispatchInvoke(_ message: [String: Any]) {
        guard let invokeId = message["id"] as? String, !invokeId.isEmpty else { return }
        let taskId = UUID()
        let task = Task { @MainActor [weak self] in
            defer { self?.invokeTasks.removeValue(forKey: taskId) }
            guard let self, !self.closed else { return }
            guard var result = await self.onInvoke(message) else { return }
            result["method"] = "link.result"
            result["id"] = invokeId
            guard !self.closed,
                  let framed = try? GhostLinkProtocol.encodeResultWithinBudget(result) else { return }
            self.enqueueControlBytes(framed)
        }
        invokeTasks[taskId] = task
    }

    /// Encrypts synchronously on MainActor so Noise nonces stay strictly ordered,
    /// then drains frames sequentially over the WebSocket.
    private func enqueueControlBytes(_ framed: Data) {
        guard !closed, let transport else { return }
        guard let wireFrames = try? transport.encryptBodyChunk(
            streamId: controlStreamId,
            data: framed,
            service: .gadget,
            endBody: false
        ) else {
            ws?.cancel(with: .protocolError, reason: nil)
            return
        }
        enqueueWireFrames(wireFrames)
    }

    private func sendReset(streamId: Int64, service: GhostServiceType, reason: String) {
        guard !closed, transportReady, let transport else { return }
        guard let wireFrames = try? transport.encryptReset(
            streamId: streamId,
            service: service,
            code: .cancelled,
            reason: reason
        ) else {
            ws?.cancel(with: .protocolError, reason: nil)
            return
        }
        enqueueWireFrames(wireFrames)
    }

    private func enqueueWireFrames(_ wireFrames: [Data]) {
        guard !closed, !wireFrames.isEmpty else { return }
        outboundQueue.append(contentsOf: wireFrames)
        guard drainTask == nil else { return }
        drainTask = Task { @MainActor [weak self] in
            await self?.drainOutbound()
        }
    }

    private func drainOutbound() async {
        defer { drainTask = nil }
        while !closed, !Task.isCancelled, !outboundQueue.isEmpty {
            guard let ws else {
                outboundQueue.removeAll()
                return
            }
            let frame = outboundQueue.removeFirst()
            do {
                try await ws.send(.data(frame))
            } catch {
                outboundQueue.removeAll()
                ws.cancel(with: .goingAway, reason: nil)
                return
            }
        }
    }

    private func receiveBinary(_ task: URLSessionWebSocketTask) async throws -> Data {
        while true {
            let msg = try await task.receive()
            switch msg {
            case .data(let d): return d
            case .string: continue
            @unknown default: continue
            }
        }
    }
}
