// MuseGhost: Muse Gadget SDK Link chat wire protocol, NDJSON event decoder,
// and bounded conversation state reducer shared by iPhone and Mac targets.
//
// Ported and adapted from the Muse Gadget SDK
// (linux/src/musegadget/link_client.py, muse_turn.py, terminal_chat.py,
// commit 3232ba6b1557, Copyright (c) Meta Platforms, Inc. and affiliates,
// Apache-2.0). Modified for MuseGhost. See NOTICE.

import Foundation

/// Errors raised by Link chat HTTP-over-Noise requests and NDJSON subscriptions.
enum GhostChatError: Error, Equatable, Sendable {
    case notConnected
    case emptyMessage
    case messageTooLarge
    case eventTooLarge
    case responseTooLarge
    case httpStatus(Int32)
    case invalidAcknowledgement
    case streamReset(String)
    case timeout
    case encodeFailed
}

/// Parsed acknowledgement returned by `POST /chat/stream`.
struct GhostChatAck: Equatable, Sendable {
    let userMessageIds: Set<String>
    let sessionId: String?
    let isThread: Bool
}

/// One message rendered in the in-app Muse conversation UI.
struct GhostChatMessage: Identifiable, Equatable, Sendable {
    enum Role: String, Equatable, Sendable {
        case user
        case assistant
    }

    let id: String
    let role: Role
    var text: String
    var streaming: Bool
    var failed: Bool
    var errorNote: String?
    var timestamp: Date

    init(
        id: String,
        role: Role,
        text: String,
        streaming: Bool = false,
        failed: Bool = false,
        errorNote: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.streaming = streaming
        self.failed = failed
        self.errorNote = errorNote
        self.timestamp = timestamp
    }
}

/// Wire builders and parsers for `POST /chat/stream` and `POST /chat/subscribe`
/// over the multiplexed Noise XX `.daemon` service.
enum GhostChatProtocol {
    static let chatPath = "/chat/stream"
    static let subscribePath = "/chat/subscribe"
    static let appId = "musegadget"
    static let maxEventBytes = 256 * 1024
    static let maxResponseBytes = 1024 * 1024
    static let maxInlineRequestBytes = 64 * 1024
    static let requestChunkBytes = 16 * 1024
    static let maxTextBytes = 64 * 1024
    static let maxMessageIdBytes = 512
    static let canonicalRowPrefix = "assistant-msg-"

    static func httpHeaders(
        _ extra: [GhostHeader] = [],
        requestId: String = UUID().uuidString.lowercased()
    ) -> [GhostHeader] {
        extra + [
            GhostHeader(key: "x-request-id", value: requestId),
            GhostHeader(key: "x-app-id", value: appId),
        ]
    }

    static func encodeSendChatBody(
        message: String,
        deviceId: String,
        sessionId: String?,
        outputModality: String = "text"
    ) throws -> Data {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GhostChatError.emptyMessage
        }
        guard message.utf8.count <= maxTextBytes else {
            throw GhostChatError.messageTooLarge
        }
        var payload: [String: Any] = [
            "message": message,
            "output_modality": outputModality,
            "device_id": deviceId,
        ]
        if let sessionId, !sessionId.isEmpty {
            payload["session_id"] = sessionId
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            throw GhostChatError.encodeFailed
        }
        return data
    }

    static func encodeSubscribeBody(sessionId: String?) throws -> Data {
        var payload: [String: Any] = [:]
        if let sessionId, !sessionId.isEmpty {
            payload["session_id"] = sessionId
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            throw GhostChatError.encodeFailed
        }
        return data
    }

    static func parseSendAck(status: Int32, body: Data) throws -> GhostChatAck {
        guard (200..<300).contains(status) else {
            throw GhostChatError.httpStatus(status)
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            throw GhostChatError.invalidAcknowledgement
        }
        let result = (obj["result"] as? [String: Any]) ?? obj
        var ids = Set<String>()
        for key in ["message_id", "reply_to_message_id"] {
            if let value = result[key] as? String, !value.isEmpty, value.utf8.count <= maxMessageIdBytes {
                ids.insert(value)
            }
        }
        let sessionId = (result["session_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let isThread = strictBool(result["is_thread"]) == true
        return GhostChatAck(userMessageIds: ids, sessionId: sessionId, isThread: isThread)
    }

    /// Canonical message identity: strips the `"assistant-msg-"` row prefix so
    /// live delta events and canonical `message.assistant` rows merge cleanly.
    static func bareMessageId(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw.utf8.count <= maxMessageIdBytes else { return nil }
        if raw.hasPrefix(canonicalRowPrefix) {
            let stripped = String(raw.dropFirst(canonicalRowPrefix.count))
            return stripped.isEmpty ? nil : stripped
        }
        return raw
    }

    /// Removes C0/C1 control characters except tab (`\t`) and newline (`\n`).
    static func stripControlCharacters(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (v <= 0x08) || (v >= 0x0B && v <= 0x1F) || (v >= 0x7F && v <= 0x9F) {
                continue
            }
            out.append(scalar)
        }
        return String(out)
    }

    /// Extracts an assistant message's final public text from a `delta.message_done`
    /// or `message.assistant` payload, following `muse_turn.py`'s `_final_text`.
    static func extractFinalText(from payload: [String: Any], messageId: String) -> String? {
        if let display = payload["display_text"] as? String {
            return display
        }
        if let transcript = ownTranscriptText(payload["transcript"], messageId: messageId) {
            return transcript
        }
        if let content = payload["content"] as? String, !content.isEmpty {
            return content
        }
        return nil
    }

    private static func ownTranscriptText(_ value: Any?, messageId: String) -> String? {
        if let direct = value as? String {
            return direct
        }
        guard let dict = value as? [String: Any],
              let rows = dict["messages"] as? [[String: Any]],
              let wanted = bareMessageId(messageId) else {
            return nil
        }
        let matching = rows.filter { row in
            (row["role"] as? String) == "assistant" && bareMessageId(row["id"] as? String) == wanted
        }
        guard let last = matching.last, let content = last["content"] as? [[String: Any]] else {
            return nil
        }
        var texts = [String]()
        for item in content {
            guard (item["type"] as? String) == "text",
                  let text = item["text"] as? String, !text.isEmpty else {
                continue
            }
            if let recipient = item["recipient"] as? String,
               recipient.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "commentary" {
                continue
            }
            texts.append(text)
        }
        return texts.joined(separator: "\n")
    }

    fileprivate static func strictBool(_ raw: Any?) -> Bool? {
        guard let num = raw as? NSNumber,
              CFGetTypeID(num) == CFBooleanGetTypeID() else {
            return nil
        }
        return num.boolValue
    }

    fileprivate static func strictInt(_ raw: Any?) -> Int? {
        guard let num = raw as? NSNumber,
              CFGetTypeID(num) != CFBooleanGetTypeID() else {
            return nil
        }
        let value = num.doubleValue
        guard value.isFinite, floor(value) == value,
              value >= Double(Int.min), value <= Double(Int.max) else {
            return nil
        }
        return Int(value)
    }
}

/// Incremental NDJSON decoder for `POST /chat/subscribe`.
/// Bounds each event line to 256 KiB and drops malformed lines without closing the stream.
final class GhostChatNDJSONDecoder {
    private var buffer = Data()

    func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    func feed(_ chunk: Data) throws -> [[String: Any]] {
        var events = [[String: Any]]()
        var cursor = chunk.startIndex
        while cursor < chunk.endIndex {
            if let newline = chunk[cursor..<chunk.endIndex].firstIndex(of: 0x0A) {
                let pieceEnd = chunk.index(after: newline)
                let pieceCount = chunk.distance(from: cursor, to: pieceEnd)
                guard buffer.count + pieceCount <= GhostChatProtocol.maxEventBytes else {
                    buffer.removeAll(keepingCapacity: false)
                    throw GhostChatError.eventTooLarge
                }
                buffer.append(chunk[cursor..<pieceEnd])
                if let event = Self.parseEventLine(buffer) {
                    events.append(event)
                }
                buffer.removeAll(keepingCapacity: true)
                cursor = pieceEnd
            } else {
                let remaining = chunk.distance(from: cursor, to: chunk.endIndex)
                guard buffer.count + remaining <= GhostChatProtocol.maxEventBytes else {
                    buffer.removeAll(keepingCapacity: false)
                    throw GhostChatError.eventTooLarge
                }
                buffer.append(chunk[cursor..<chunk.endIndex])
                break
            }
        }
        return events
    }

    func finish() -> [[String: Any]] {
        guard !buffer.isEmpty else { return [] }
        let trailing = buffer
        buffer.removeAll(keepingCapacity: false)
        if let event = Self.parseEventLine(trailing) {
            return [event]
        }
        return []
    }

    static func parseEventLine(_ raw: Data) -> [String: Any]? {
        guard let text = String(data: raw, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
              (obj["type"] as? String) == "event" else {
            return nil
        }
        return obj
    }
}

/// Deterministic, bounded conversation state machine for a single Muse chat `session_id`.
/// Merges streamed `delta.*` events with canonical `message.assistant` / `message.user` rows,
/// suppresses echoes of locally-sent messages by acknowledged message ID, and tracks agent status.
struct GhostChatReducer: Equatable, Sendable {
    static let maxMessages = 60
    static let maxSeenUserIds = 256
    static let maxPendingUserEvents = 64

    private static let terminalTaskStatuses: Set<String> = [
        "completed", "failed", "errored", "cancelled", "canceled",
    ]
    private static let idleActivityCodes: Set<String> = ["", "online", "idle"]

    struct ApplyResult: Equatable, Sendable {
        var latestAssistantText: String?
        var completedAssistantText: String?
    }

    var sessionId: String?
    private(set) var messages: [GhostChatMessage] = []
    private(set) var activityText: String?
    private(set) var isBusy = false

    private var deltaSeq: Int?
    private var assistantRowSeq: Int?
    private var userRowSeq: Int?
    private var seenUserIds = Set<String>()
    private var seenUserIdOrder = [String]()
    private var pendingUserEvents = [(id: String, text: String)]()
    private var inFlightSendCount = 0
    private var finalizedAssistantTextById = [String: String]()
    private var trackedAssistantIds = Set<String>()

    init(sessionId: String? = nil) {
        self.sessionId = sessionId
    }

    static func == (lhs: GhostChatReducer, rhs: GhostChatReducer) -> Bool {
        lhs.sessionId == rhs.sessionId
            && lhs.messages == rhs.messages
            && lhs.activityText == rhs.activityText
            && lhs.isBusy == rhs.isBusy
    }

    @discardableResult
    mutating func beginLocalSend(localId: String = UUID().uuidString.lowercased(), text: String, at date: Date = Date()) -> GhostChatMessage {
        let cleaned = GhostChatProtocol.stripControlCharacters(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let msg = GhostChatMessage(id: localId, role: .user, text: cleaned, streaming: false, failed: false, timestamp: date)
        messages.append(msg)
        trimMessagesIfNeeded()
        inFlightSendCount += 1
        isBusy = true
        return msg
    }

    mutating func completeLocalSend(localId: String, ack: GhostChatAck) {
        if let idx = messages.lastIndex(where: { $0.id == localId && $0.role == .user }) {
            messages[idx].failed = false
            messages[idx].errorNote = nil
        }
        for id in ack.userMessageIds {
            rememberUserMessageId(id)
        }
        if sessionId == nil, let ackSession = ack.sessionId {
            sessionId = ackSession
        }
        inFlightSendCount = max(0, inFlightSendCount - 1)
        if inFlightSendCount == 0 {
            flushPendingUserEvents()
        }
    }

    mutating func failLocalSend(localId: String, errorNote: String) {
        if let idx = messages.lastIndex(where: { $0.id == localId && $0.role == .user }) {
            messages[idx].failed = true
            messages[idx].errorNote = errorNote
        }
        inFlightSendCount = max(0, inFlightSendCount - 1)
        if inFlightSendCount == 0 {
            flushPendingUserEvents()
            if !messages.contains(where: { $0.role == .assistant && $0.streaming }) {
                isBusy = false
                activityText = nil
            }
        }
    }

    mutating func resetForReconnect() {
        deltaSeq = nil
        assistantRowSeq = nil
        userRowSeq = nil
        activityText = nil
    }

    mutating func clear() {
        messages.removeAll()
        activityText = nil
        isBusy = false
        deltaSeq = nil
        assistantRowSeq = nil
        userRowSeq = nil
        seenUserIds.removeAll()
        seenUserIdOrder.removeAll()
        pendingUserEvents.removeAll()
        finalizedAssistantTextById.removeAll()
        trackedAssistantIds.removeAll()
    }

    @discardableResult
    mutating func apply(_ event: [String: Any], at date: Date = Date()) -> ApplyResult {
        guard (event["type"] as? String) == "event",
              let payload = event["payload"] as? [String: Any],
              let name = event["event"] as? String else {
            return ApplyResult()
        }

        let eventSession = (payload["session_id"] as? String) ?? (event["session_id"] as? String)
        if let sessionId, !sessionId.isEmpty,
           let eventSession, !eventSession.isEmpty,
           eventSession != sessionId {
            return ApplyResult()
        }

        switch name {
        case "delta.message_start", "delta.text_append", "delta.message_done", "message.assistant":
            return applyAssistantEvent(name: name, event: event, payload: payload, at: date)
        case "message.user":
            applyUserEvent(event: event, payload: payload, at: date)
            return ApplyResult()
        case "agent.status":
            applyAgentStatus(payload: payload)
            return ApplyResult()
        case "task.status":
            applyTaskStatus(payload: payload)
            return ApplyResult()
        default:
            return ApplyResult()
        }
    }

    // MARK: - Private reducers

    private mutating func applyAssistantEvent(
        name: String,
        event: [String: Any],
        payload: [String: Any],
        at date: Date
    ) -> ApplyResult {
        if let role = payload["role"] as? String, role != "assistant" {
            return ApplyResult()
        }
        if let seq = GhostChatProtocol.strictInt(event["seq"]) {
            if name == "message.assistant" {
                if let last = assistantRowSeq, seq <= last { return ApplyResult() }
                assistantRowSeq = seq
            } else {
                if let last = deltaSeq, seq <= last { return ApplyResult() }
                deltaSeq = seq
            }
        }

        let rawId = (payload["message_id"] as? String)
            ?? (event["message_id"] as? String)
            ?? (payload["id"] as? String)
        guard let bareId = GhostChatProtocol.bareMessageId(rawId) else {
            return ApplyResult()
        }

        var existingIdx = messages.lastIndex(where: { $0.role == .assistant && $0.id == bareId })
        let wasDone: Bool = {
            if let idx = existingIdx { return !messages[idx].streaming }
            return finalizedAssistantTextById[bareId] != nil
        }()

        if name == "delta.message_start" {
            trackedAssistantIds.insert(bareId)
            isBusy = true
            return ApplyResult()
        }

        if name == "delta.text_append" {
            guard !wasDone, let deltaRaw = payload["text"] as? String, !deltaRaw.isEmpty else {
                return ApplyResult()
            }
            let delta = GhostChatProtocol.stripControlCharacters(deltaRaw)
            guard !delta.isEmpty else { return ApplyResult() }
            trackedAssistantIds.insert(bareId)
            isBusy = true
            activityText = nil

            if let idx = existingIdx {
                let candidate = messages[idx].text + delta
                if candidate.utf8.count <= GhostChatProtocol.maxTextBytes {
                    messages[idx].text = candidate
                }
                return ApplyResult(latestAssistantText: messages[idx].text, completedAssistantText: nil)
            } else {
                guard delta.utf8.count <= GhostChatProtocol.maxTextBytes else { return ApplyResult() }
                messages.append(GhostChatMessage(id: bareId, role: .assistant, text: delta, streaming: true, timestamp: date))
                trimMessagesIfNeeded()
                return ApplyResult(latestAssistantText: delta, completedAssistantText: nil)
            }
        }

        // delta.message_done or message.assistant
        if name == "delta.message_done" && wasDone {
            return ApplyResult()
        }

        let ready = (name == "delta.message_done") || (GhostChatProtocol.strictBool(payload["display_text_ready"]) != false)
        let extracted = GhostChatProtocol.extractFinalText(from: payload, messageId: rawId ?? bareId)
            .map { GhostChatProtocol.stripControlCharacters($0) }

        var finalText: String?
        if let extracted, extracted.utf8.count <= GhostChatProtocol.maxTextBytes {
            if ready || (!extracted.isEmpty && !wasDone) {
                finalText = extracted
            }
        }

        if let text = finalText {
            if text.isEmpty {
                if let idx = existingIdx {
                    messages.remove(at: idx)
                    existingIdx = nil
                }
                if ready {
                    finalizedAssistantTextById[bareId] = ""
                }
            } else if let idx = existingIdx {
                messages[idx].text = text
                if ready { messages[idx].streaming = false }
            } else {
                messages.append(GhostChatMessage(id: bareId, role: .assistant, text: text, streaming: !ready, timestamp: date))
                trimMessagesIfNeeded()
                existingIdx = messages.count - 1
            }
        } else if ready, let idx = existingIdx {
            messages[idx].streaming = false
        }

        if ready {
            activityText = nil
            if !messages.contains(where: { $0.role == .assistant && $0.streaming }) {
                isBusy = false
            }
            let currentText = existingIdx.map { messages[$0].text } ?? finalText ?? ""
            let previousFinal = finalizedAssistantTextById[bareId]
            finalizedAssistantTextById[bareId] = currentText
            if !currentText.isEmpty && currentText != previousFinal {
                return ApplyResult(latestAssistantText: currentText, completedAssistantText: currentText)
            }
            return ApplyResult(latestAssistantText: currentText.isEmpty ? nil : currentText, completedAssistantText: nil)
        }

        let currentText = existingIdx.map { messages[$0].text }
        return ApplyResult(latestAssistantText: currentText, completedAssistantText: nil)
    }

    private mutating func applyUserEvent(event: [String: Any], payload: [String: Any], at date: Date) {
        if let role = payload["role"] as? String, role != "user" { return }
        if GhostChatProtocol.strictBool(payload["display_text_ready"]) == false { return }
        if let seq = GhostChatProtocol.strictInt(event["seq"]) {
            if let last = userRowSeq, seq <= last { return }
            userRowSeq = seq
        }
        let rawId = (payload["message_id"] as? String)
            ?? (event["message_id"] as? String)
            ?? (payload["id"] as? String)
        guard let identifier = rawId, !identifier.isEmpty,
              identifier.utf8.count <= GhostChatProtocol.maxMessageIdBytes,
              !seenUserIds.contains(identifier) else {
            return
        }
        let rawText = (payload["display_text"] as? String)
            ?? (payload["content"] as? String)
            ?? (payload["text"] as? String)
        guard let rawText else { return }
        let cleaned = GhostChatProtocol.stripControlCharacters(rawText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.utf8.count <= GhostChatProtocol.maxTextBytes else { return }

        if inFlightSendCount > 0 {
            if pendingUserEvents.count < Self.maxPendingUserEvents {
                pendingUserEvents.append((identifier, cleaned))
            }
            return
        }
        rememberUserMessageId(identifier)
        messages.append(GhostChatMessage(id: identifier, role: .user, text: cleaned, timestamp: date))
        trimMessagesIfNeeded()
    }

    private mutating func applyAgentStatus(payload: [String: Any]) {
        let code = (payload["activity_code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let text = (payload["activity_text"] as? String)
            .map { GhostChatProtocol.stripControlCharacters($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : String($0.prefix(160)) }

        if let code, Self.idleActivityCodes.contains(code) || Self.terminalTaskStatuses.contains(code) {
            isBusy = false
            activityText = nil
        } else if code != nil || text != nil {
            isBusy = true
            if let text { activityText = text }
        }
    }

    private mutating func applyTaskStatus(payload: [String: Any]) {
        guard let status = (payload["status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return
        }
        if Self.terminalTaskStatuses.contains(status) {
            isBusy = false
            activityText = nil
        } else if status == "running" {
            isBusy = true
        }
    }

    private mutating func rememberUserMessageId(_ id: String) {
        guard !id.isEmpty else { return }
        if seenUserIds.insert(id).inserted {
            seenUserIdOrder.append(id)
            while seenUserIdOrder.count > Self.maxSeenUserIds {
                let evicted = seenUserIdOrder.removeFirst()
                seenUserIds.remove(evicted)
            }
        }
    }

    private mutating func flushPendingUserEvents() {
        let queued = pendingUserEvents
        pendingUserEvents.removeAll()
        for item in queued where !seenUserIds.contains(item.id) {
            rememberUserMessageId(item.id)
            messages.append(GhostChatMessage(id: item.id, role: .user, text: item.text))
        }
        trimMessagesIfNeeded()
    }

    private mutating func trimMessagesIfNeeded() {
        if messages.count > Self.maxMessages {
            messages.removeFirst(messages.count - Self.maxMessages)
        }
    }
}
