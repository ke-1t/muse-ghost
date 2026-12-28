import Foundation

/// The route from this phone back to itself, provided by a separate loopback
/// VPN app (the prepared path is Clash Mi with `Docs/BooDive-Loopback.yaml`).
///
/// BooDive ships no packet-tunnel extension of its own: that entitlement
/// needs a paid Apple Developer Program membership, and this fork is built
/// to sign with a free Personal Team. Instead the owner's VPN must return
/// 10.7.0.1 to this phone. That is proved, never assumed: a random value
/// sent to our own listener through the address has to come back
/// (`LoopbackProbe`). BooDive never starts, stops or reconfigures the
/// owner's VPN; it only checks that the route answers.
@MainActor final class RecoveryTunnel {
    /// True once the external route has been proved for this session.
    private(set) var shared = false
    /// Kept for the report shape. BooDive displaces no VPN: iOS runs one at
    /// a time and the loopback VPN is the one that has to be running.
    private(set) var displaced = false
    enum Launch { case app, control }

    /// Probe early, while the screen picker is being approved, so `start`
    /// rarely has to wait for the answer.
    private var loopback: Task<Bool, Never>?
    func checkExistingRoute() {
        guard loopback == nil, LoopbackProbe.hasVPN() else { return }
        loopback = Task { await LoopbackProbe.returns() }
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
            loopback = nil
            throw FlightFault.vpnPermission
        }
        let returns: Bool
        if let loopback {
            returns = await loopback.value
            self.loopback = nil
        } else {
            returns = await LoopbackProbe.returns()
        }
        try Task.checkCancellation()
        guard returns else { throw FlightFault.vpnStart }
        shared = true
    }

    /// The owner's VPN is theirs to stop. Ending a session only forgets
    /// that the route was proved.
    func requestStop() {}
    func close() async -> Bool {
        loopback?.cancel()
        loopback = nil
        shared = false
        return true
    }
    /// Nothing of BooDive's is installed in iOS VPN settings to remove.
    func remove() async throws {}
}

#if DIVE_FLIGHT
extension RecoveryTunnel {
    /// The route is up while it was proved and a VPN interface still
    /// exists. If the owner turns the loopback VPN off mid-session, the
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
