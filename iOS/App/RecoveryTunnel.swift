import Foundation

/// The route from this phone back to itself, provided by the official
/// WireGuard app paired with MuseGhost's local responder (`GhostWireGuard`) on
/// 127.0.0.1:51820.
///
/// MuseGhost ships no packet-tunnel extension of its own: that entitlement
/// needs a paid Apple Developer Program membership, and this fork is built
/// to sign with a free Personal Team. Instead WireGuard routes 10.7.0.1/32
/// to MuseGhost's local responder, which reflects packets back to 10.7.0.2.
/// That route is proved, never assumed (`LoopbackProbe`). MuseGhost never
/// starts, stops or reconfigures WireGuard itself; it only runs its own
/// responder while needed and checks that the route answers.
@MainActor final class RecoveryTunnel {
    /// True once the external route has been proved for this session.
    private(set) var shared = false
    /// Kept for the report shape. MuseGhost displaces no VPN: iOS runs one at
    /// a time and the loopback VPN is the one that has to be running.
    private(set) var displaced = false
    enum Launch { case app, control }

    private let responder = GhostWireGuard.shared
    private var listening = false

    /// Probe early, while the screen picker is being approved, so `start`
    /// rarely has to wait for the answer.
    private var loopback: Task<Bool, Never>?
    func checkExistingRoute() {
        guard loopback == nil, LoopbackProbe.hasVPN() else { return }
        listening = true
        loopback = Task { [responder] in
            do { try await responder.start() } catch { return false }
            return await LoopbackProbe.returns()
        }
    }

    /// `service` and `launch` no longer select anything: an external
    /// loopback route reflects every port, so there is no port to follow
    /// and no profile of ours to switch to. They stay in the signature so
    /// call sites keep reading the same.
    func start(service: UInt16 = FlightPort.usual, launch: Launch = .app) async throws {
        _ = service
        _ = launch
        shared = false
        displaced = false
        guard LoopbackProbe.hasVPN() else {
            await stopResponder()
            throw FlightFault.vpnPermission
        }
        do {
            try await responder.start()
            listening = true
        } catch {
            await stopResponder()
            throw FlightFault.vpnStart
        }
        let before = responder.handshakeCount
        let returns: Bool
        if let loopback {
            let early = await loopback.value
            self.loopback = nil
            returns = early ? true : await probeAfterHandshake(after: before)
        } else {
            returns = await probeAfterHandshake(after: before)
        }
        do {
            try Task.checkCancellation()
        } catch {
            await stopResponder()
            throw error
        }
        guard returns else {
            await stopResponder()
            throw FlightFault.vpnStart
        }
        shared = true
    }

    private func probeAfterHandshake(after before: Int) async -> Bool {
        if await LoopbackProbe.returns() { return true }
        guard !Task.isCancelled else { return false }
        // WireGuard rate-limits handshakes to every 5s; if it was mid-backoff
        // when our listener opened, wait for the next handshake then probe once more.
        guard await responder.waitForHandshake(after: before, timeout: 5.5), !Task.isCancelled else {
            return false
        }
        return await LoopbackProbe.returns()
    }

    private func stopResponder() async {
        loopback?.cancel()
        loopback = nil
        if listening {
            listening = false
            await responder.stop()
        }
    }

    /// The owner's VPN is theirs to stop. Ending a session stops our local
    /// WireGuard responder and forgets that the route was proved.
    func requestStop() {
        Task { await stopResponder() }
    }
    func close() async -> Bool {
        await stopResponder()
        shared = false
        return true
    }
    /// Nothing of MuseGhost's is installed in iOS VPN settings to remove.
    func remove() async throws {}
}

#if DIVE_FLIGHT
extension RecoveryTunnel {
    /// The route is up while it was proved and a VPN interface still
    /// exists. If the owner turns WireGuard off mid-session, the
    /// interface goes away and this turns false.
    var connected: Bool { shared && LoopbackProbe.hasVPN() }
    /// -4 is the long-standing report value for "the owner's VPN carried
    /// it"; -1 means the route is down.
    func progress() async -> Int { connected ? -4 : -1 }
    /// No-ops: an external loopback route needs no port following and no
    /// time-boxed port search. Every high port already reflects.
    func follow(_ port: UInt16) async { _ = port }
    func search(_ on: Bool) async { _ = on }
}
#endif
