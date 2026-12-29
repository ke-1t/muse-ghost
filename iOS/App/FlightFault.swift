import Foundation

/// A failure the owner can act on. The code is stable: it appears on screen, in
/// the copied report and in Docs/Troubleshooting.md. Never reuse a number.
struct FlightFault: Error, Equatable, Sendable {
    enum Fix: Equatable, Sendable { case retry, pair, prepare, appSettings, signIn, none }
    let code: Int
    let title: String
    /// What happened, in one or two sentences.
    let message: String
    /// What to do, in order. Shown as a numbered list, with the names of things on screen in **bold**.
    var steps: [String] = []
    var fix: Fix = .retry
    /// Fixed words and numbers for the report. Never device or account text.
    var trace: String? = nil
    /// What the remote service answered, if it refused a session.
    var trouble: ServiceTrouble? = nil

    var label: String { "MD-\(code)" }
    /// Often gone a moment later, so setup tries again by itself first. Nothing
    /// here needs the owner, repeats an input or writes to iOS without a check.
    var passes: Bool { [21, 22, 31, 35, 36, 37, 39, 42, 44, 45, 46, 49, 51, 61, 64].contains(code) }
    /// Waits for something the owner does elsewhere. Coming back is the retry.
    var awaitsReturn: Bool { [38, 40, 41, 52, 61].contains(code) }
    func traced(_ text: String) -> Self {
        var copy = self
        copy.trace = text
        return copy
    }
    static func == (a: Self, b: Self) -> Bool { a.code == b.code }
}
extension FlightFault: LocalizedError { var errorDescription: String? { message } }

extension FlightFault {
    // MARK: 10–19 Pairing
    static let localNetwork = Self(code: 10, title: "Allow Local Network",
        message: "iOS blocked MuseGhost from finding this iPhone.",
        steps: ["Tap **Open Settings** and turn on **Local Network**.",
                "Not there? Open **Settings › Privacy & Security › Local Network**.",
                "Come back and try again."], fix: .appSettings)
    static let pairWiFi = Self(code: 11, title: "Join Wi-Fi to pair",
        message: "iOS only pairs over Wi-Fi. It doesn’t need internet access.",
        steps: ["Turn off Airplane Mode and join a Wi-Fi network you trust.",
                "If you’re away from Wi-Fi, another phone’s hotspot works.",
                "Tap Pair again."], fix: .pair)
    static let pairTimeout = Self(code: 12, title: "Pairing timed out",
        message: "iOS got no approval in time.",
        steps: ["Tap **Pair again**, then open **Settings › Privacy & Security › Developer Mode**.",
                "Not there? Wait 10 seconds, close Settings from the app switcher and open it again.",
                "If it’s off, turn it on. Restart, unlock, tap **Turn On** and pair again.",
                "Choose **MuseGhost** and approve."], fix: .pair)
    static let pairDeclined = Self(code: 13, title: "Pairing didn’t finish",
        message: "iOS connected but didn’t confirm the pairing.",
        steps: ["Tap **Pair again** and choose **MuseGhost** in Developer Mode.",
                "If it fails twice, restart your iPhone."], fix: .pair)
    static let pairLocked = Self(code: 14, title: "Keep your iPhone unlocked",
        message: "Your iPhone locked before pairing finished.",
        steps: ["Unlock it and tap **Pair again**."], fix: .pair)
    static let pairSaved = Self(code: 15, title: "Pair this iPhone again",
        message: "MuseGhost couldn’t read its saved pairing.",
        steps: ["Unlock your iPhone and tap **Pair again**."], fix: .pair)
    static let pairSetup = Self(code: 16, title: "Couldn’t start pairing",
        message: "MuseGhost couldn’t open its pairing service.",
        steps: ["Close MuseGhost from the app switcher and open it again.",
                "Tap **Pair again**. If it still fails, restart your iPhone."], fix: .pair)

    // MARK: 20–29 Loopback VPN (official WireGuard app + MuseGhost local responder)
    static let vpnPermission = Self(code: 20, title: "The loopback VPN isn’t on yet",
        message: "The loopback tunnel isn’t on yet. First install WireGuard if needed, export the config from Settings › Connection, and turn it on.",
        steps: ["Install the **WireGuard** app from the App Store if you don’t have it yet.",
                "In MuseGhost, open **Settings › Connection**, tap **Export WireGuard config**, and import **MuseGhost-Loopback.conf** into **WireGuard**.",
                "In **WireGuard**, turn on **MuseGhost-Loopback** and allow the VPN configuration if iOS asks.",
                "Come back to MuseGhost and tap **Try again**."])
    static let vpnStart = Self(code: 21, title: "The loopback VPN didn’t answer",
        message: "A VPN is connected, but it didn’t return MuseGhost’s address to this iPhone.",
        steps: ["In **WireGuard**, check **MuseGhost-Loopback** is the tunnel turned on.",
                "Turn it off and on again, then come back to MuseGhost and tap **Try again**.",
                "Another VPN or ad blocker may have taken the connection instead."])
    /// The same without any network.
    static let vpnOffline = Self(code: 21, title: "The loopback VPN didn’t answer",
        message: "This iPhone is offline, and the loopback route didn’t answer.",
        steps: ["Reconnect **MuseGhost-Loopback** in **WireGuard**.",
                "Join a Wi-Fi network. It doesn’t need internet access.",
                "Tap **Try again**."])
    static let vpnLost = Self(code: 22, title: "The loopback VPN stopped",
        message: "The VPN MuseGhost was using turned off, usually because another VPN reconnected.",
        steps: ["Turn **MuseGhost-Loopback** back on in **WireGuard**.",
                "Turn off **Connect On Demand** in any other VPN that keeps coming back.",
                "Tap **Try again**."])
    static let vpnStop = Self(code: 23, title: "Reconnect the loopback VPN",
        message: "MuseGhost couldn’t confirm the loopback route is still there.",
        steps: ["Open **WireGuard** and reconnect **MuseGhost-Loopback**.",
                "Come back and try again."])

    // MARK: 30–39 Opening controls
    static let cellular = Self(code: 30, title: "Start once without cellular",
        message: "iOS won’t open its controls while cellular is the only network.",
        steps: ["Join Wi-Fi, or turn on **Airplane Mode** in Control Center.",
                "Tap **Try again** and wait for MuseGhost to connect.",
                "Turn cellular back on when asked. The session keeps working."])
    static let notFound = Self(code: 31, title: "Restart to bring back controls",
        message: "iOS isn’t running the service that lets MuseGhost tap and type. A restart usually fixes that.",
        steps: ["Restart your iPhone and unlock it.",
                "Join Wi-Fi, then try again in MuseGhost.",
                "Still stuck? Turn **Developer Mode** off and on in **Settings › Privacy & Security**."])
    /// The same with a likelier way out, going by what this phone reports.
    static let notFoundOffline = Self(code: 31, title: "Join Wi-Fi and try again",
        message: "Without Wi-Fi, iOS may not run the service that lets MuseGhost tap and type.",
        steps: ["Join a Wi-Fi network. It doesn’t need internet access, and another phone’s hotspot works.",
                "Tap **Try again**.",
                "Still stuck? Restart your iPhone, unlock it and try again."])
    static let notFoundThroughVPN = Self(code: 31, title: "Check the loopback VPN",
        message: "MuseGhost went through your VPN and didn’t find iOS’s control service there.",
        steps: ["In **WireGuard**, turn **MuseGhost-Loopback** off and on again.",
                "Join Wi-Fi, or turn on **Airplane Mode** for the first connection.",
                "Still stuck? Restart your iPhone, unlock it and try again."])
    static let notFoundAfterRestart = Self(code: 31, title: "Reset Developer Mode",
        message: "The restart didn’t bring back the iOS service that lets MuseGhost tap and type.",
        steps: ["Turn it off in **Settings › Privacy & Security › Developer Mode**. Your iPhone restarts.",
                "Turn it on there again. After the second restart, unlock and tap **Turn On**.",
                "Keep the loopback VPN connected, and turn off other VPNs and ad blockers.",
                "Still stuck? Tap **Details** and send the report."])
    static let occupied = Self(code: 32, title: "Another VPN is answering",
        message: "Something else replied at the address MuseGhost uses to reach this iPhone.",
        steps: ["Turn off other VPN, proxy and ad-blocking apps, keeping only the loopback VPN.",
                "Tap **Try again**. If it still happens, restart your iPhone."])
    static let pairingRejected = Self(code: 33, title: "Pair this iPhone again",
        message: "iOS no longer knows this pairing. That can follow a passcode change or a reset.",
        steps: ["Join Wi-Fi and tap **Pair again**.",
                "Choose **MuseGhost** in **Settings › Privacy & Security › Developer Mode**."], fix: .pair)
    static let identity = Self(code: 34, title: "That wasn’t this iPhone",
        message: "Something else answered in this iPhone’s place, so MuseGhost stopped before sending anything.",
        steps: ["Keep only the loopback VPN connected and try again.",
                "Restored or replaced this iPhone? Pair it again."], fix: .pair)
    static let verification = Self(code: 35, title: "The pairing check stalled",
        message: "iOS answered, then stopped before confirming the pairing.",
        steps: ["Keep your iPhone unlocked and tap **Try again**.",
                "If it fails twice, restart your iPhone.",
                "Still stuck? In MuseGhost’s settings, open **Connection** and tap **Pair again**."])
    static let tunnel = Self(code: 36, title: "The control connection stalled",
        message: "iOS knows this iPhone but didn’t open its secure control connection.",
        steps: ["Restart your iPhone, unlock it and try again.",
                "Keep only the loopback VPN connected.",
                "Still stuck? In MuseGhost’s settings, open **Connection** and tap **Pair again**."])
    static let services = Self(code: 37, title: "iOS controls didn’t respond",
        message: "The secure connection opened, but iOS didn’t list its control services.",
        steps: ["Wait a few seconds and tap **Try again**.",
                "If it fails twice, restart your iPhone."])
    static let locked = Self(code: 38, title: "Unlock your iPhone",
        message: "iOS only opens its controls while your iPhone is unlocked.",
        steps: ["Unlock it and tap **Try again**."])
    static let internalProblem = Self(code: 39, title: "Something went wrong in MuseGhost",
        message: "The connection couldn’t start inside the app.",
        steps: ["Close MuseGhost from the app switcher and open it again.",
                "If it keeps happening, tap **Details** and send the report."])

    // MARK: 40–59 Developer support
    static let developerMode = Self(code: 40, title: "Turn on Developer Mode",
        message: "iOS only offers its controls while Developer Mode is on.",
        steps: ["Open **Settings › Privacy & Security › Developer Mode** and turn it on.",
                "Restart, unlock, tap **Turn On** and enter your passcode.",
                "Come back and tap **Try again**."])
    static let supportWiFi = Self(code: 41, title: "Join Wi-Fi",
        message: "Setup downloads 20.5 MB once. After that, cellular is fine.",
        steps: ["Join a Wi-Fi network with internet access.",
                "Tap **Try again**."], fix: .prepare)
    static let download = Self(code: 42, title: "The download didn’t finish",
        message: "GitHub and its backup, jsDelivr, didn’t answer. Finished files are kept.",
        steps: ["Check that this Wi-Fi has internet access.",
                "If your network blocks both sites, connect your usual VPN and tap **Try again**."],
        fix: .prepare)
    static let storage = Self(code: 43, title: "Free up some space",
        message: "Setup needs about 60 MB.",
        steps: ["Make room in **Settings › General › iPhone Storage**.",
                "Tap **Try again**."], fix: .prepare)
    static let integrity = Self(code: 44, title: "The files didn’t match",
        message: "A downloaded file wasn’t the expected one, so nothing was installed.",
        steps: ["Tap **Try again** for a fresh copy.",
                "If it repeats, use another network. Some replace downloads."], fix: .prepare)
    static let request = Self(code: 45, title: "iOS didn’t give a signing request",
        message: "iOS stopped before MuseGhost could ask Apple to approve the files.",
        steps: ["Keep your iPhone unlocked and tap **Try again**.",
                "If it fails twice, restart your iPhone."], fix: .prepare)
    static let apple = Self(code: 46, title: "Couldn’t reach Apple",
        message: "Apple has to approve the control files, and its server didn’t answer.",
        steps: ["Check that this Wi-Fi has internet access.",
                "Turn off content filters and DNS blockers. They often block gs.apple.com.",
                "Tap **Try again**."], fix: .prepare)
    static let denied = Self(code: 47, title: "Apple didn’t approve this version",
        message: "Apple’s server declined these control files for this iPhone.",
        steps: ["Check for a newer MuseGhost build.",
                "On an iOS beta, support may arrive after Apple’s next release."], fix: .prepare)
    static let install = Self(code: 48, title: "iOS didn’t install the controls",
        message: "Apple approved the files, but iOS didn’t confirm the installation.",
        steps: ["Tap **Try again**. MuseGhost checks what’s installed first.",
                "If it still isn’t ready, restart your iPhone and check once more."])
    static let settling = Self(code: 49, title: "iOS is still getting ready",
        message: "The controls are installed. iOS hasn’t started them yet.",
        steps: ["Wait 30 seconds, then tap **Try again**.",
                "If it takes longer, restart your iPhone."])
    static let existing = Self(code: 50, title: "Restart your iPhone",
        message: "Apple’s control files are installed, but the controls aren’t running.",
        steps: ["Restart your iPhone and unlock it.",
                "Tap **Try again**.",
                "Use Xcode? Connecting this iPhone to it once also updates the files."])
    static let inventory = Self(code: 51, title: "Couldn’t check what’s installed",
        message: "iOS didn’t say whether the control files are there, so MuseGhost changed nothing.",
        steps: ["Keep your iPhone unlocked and on Wi-Fi, then tap **Try again**.",
                "If it fails twice, restart your iPhone."])
    static let paused = Self(code: 52, title: "Setup paused",
        message: "MuseGhost left the screen before setup finished.",
        steps: ["Tap **Try again** and keep MuseGhost open. Finished downloads are kept."], fix: .prepare)

    // MARK: 60–69 Screen and input
    static let foreground = Self(code: 60, title: "Your iPhone needs a restart",
        message: "A part of iOS stopped answering, so MuseGhost can’t see which app is in front.",
        steps: ["Restart your iPhone, unlock it and tap **Try again**.",
                "Still there? Close Xcode and Accessibility Inspector on your Mac, and other apps that control this iPhone."])
    static let panelOpen = Self(code: 61, title: "Come back to MuseGhost",
        message: "A system panel stayed open, so setup stopped.",
        steps: ["Close the panel, stay in MuseGhost and tap **Try again**."])
    static let networkChange = Self(code: 62, title: "The network didn’t change in time",
        message: "MuseGhost was waiting for you to change Airplane Mode or Cellular Data.",
        steps: ["Turn cellular back on if you still need it.",
                "Tap **Try again** when you’re ready."])
    static let home = Self(code: 63, title: "The Home Screen didn’t open",
        message: "MuseGhost couldn’t confirm a safe place to start.",
        steps: ["Keep your iPhone unlocked and upright, then start again."])
    static let setupTimeout = Self(code: 64, title: "Setup took too long",
        message: "Setup took too long, so MuseGhost stopped.",
        steps: ["Tap **Try again**.",
                "If it repeats, restart your iPhone."])

    static let restoreCellular = Self(code: 65, title: "Turn cellular back on",
        message: "MuseGhost stopped while this iPhone was offline.",
        steps: [restoreStep], fix: .retry)
    static let restoreStep = "Turn off **Airplane Mode**, or turn **Cellular Data** back on in Control Center."

    // MARK: 70–79 Session
    static func session(_ message: String) -> Self {
        Self(code: 70, title: "Session ended", message: message)
    }
    static let microphone = Self(code: 71, title: "Microphone is off",
        message: "MuseGhost needs microphone permission to share your screen.",
        steps: ["Tap **Open Settings** and turn on **Microphone**."], fix: .appSettings)
    static let noMedia = Self(code: 72, title: "Screen sharing stopped",
        message: "Your screen or microphone stopped reaching MuseGhost.",
        steps: ["Start again, turn on **Microphone** and choose **Share Entire Screen**.",
                "Check your internet connection, and keep the loopback VPN connected."])
    static func service(_ message: String, by name: String = "Muse") -> Self {
        Self(code: 73, title: "Couldn’t reach \(name)", message: message,
             steps: ["Check your internet connection and try again.",
                     "Keep the loopback VPN connected while MuseGhost works."])
    }
    static func account(_ message: String, at name: String = "Muse") -> Self {
        Self(code: 74, title: "\(name) needs attention", message: message, fix: .signIn)
    }
    static func refused(_ trouble: ServiceTrouble) -> Self {
        let message: String, steps: [String]
        switch trouble.kind {
        case .usage:
            message = "You’ve reached your Muse session limit."
            steps = ["Check your Muse account status.", "Start again after it resets."]
        case .access:
            return Self(code: 76, title: "This account can’t connect",
                message: "The Muse service declined this pairing. MuseGhost is free and has no plan of its own.",
                steps: ["Check your Muse account and SDK token.",
                        "In MuseGhost’s settings, open **Connection**, unpair Muse, and pair again."], trace: trouble.note, trouble: trouble)
        case .setup:
            message = "The Muse service didn’t accept how MuseGhost started the session."
            steps = ["Update MuseGhost to the latest build, then try again.",
                     "Up to date already? Tap **Details** and send the report."]
        case .expired:
            message = "The session reached its maximum length."
            steps = ["Tap **Try again** to start a new one."]
        case .backlog, .unacknowledged, .rejected, .other:
            message = "Muse reported a problem and couldn’t continue. Your setup is fine."
            steps = ["Tap **Try again**.", "If it keeps happening, tap **Details** and send the report."]
        }
        return Self(code: 75, title: "Muse stopped the session", message: message, steps: steps, trace: trouble.note, trouble: trouble)
    }

    /// The remote service answered the session request with an error status.
    static func declined(_ status: Int, _ reply: Data) -> Self {
        let event = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
        guard !(500...599).contains(status) else {
            return Self.service("Muse isn’t available right now. The service had a problem starting the session.").traced("HTTP \(status)")
        }
        let trouble = ServiceTrouble(event, status: status)
        return Self.refused(trouble).traced("HTTP \(status) \(trouble.note)")
    }

    static let guide = URL(string: "https://github.com/ke-1t/muse-ghost/blob/main/Docs/Troubleshooting.md")!
    var link: URL { URL(string: Self.guide.absoluteString + "#" + label.lowercased()) ?? Self.guide }

    /// Every fixed entry, for tests and for checking the guide.
    static let all: [Self] = [.localNetwork, .pairWiFi, .pairTimeout, .pairDeclined, .pairLocked, .pairSaved, .pairSetup,
        .vpnPermission, .vpnStart, .vpnLost, .vpnStop,
        .cellular, .notFound, .occupied, .pairingRejected, .identity, .verification, .tunnel, .services, .locked, .internalProblem,
        .developerMode, .supportWiFi, .download, .storage, .integrity, .request, .apple, .denied, .install, .settling, .existing, .inventory, .paused,
        .foreground, .panelOpen, .networkChange, .home, .setupTimeout, .restoreCellular,
        .session("Ended."), .microphone, .noMedia, .service("Unavailable."), .account("Expired."),
        .refused(ServiceTrouble([:])), .refused(ServiceTrouble([:], status: 403))]
}

/// An error from a remote service, reduced to fixed words. Its own text can quote
/// what was typed or shown, so that text is never kept, displayed or reported.
struct ServiceTrouble: Equatable, Sendable {
    enum Kind: String, Sendable {
        case backlog, unacknowledged, rejected, usage, access, expired, setup, other
    }
    let kind: Kind
    /// Short name for the error, only if it looks like an identifier.
    let code: String

    /// `status` is the answer to starting a session. It says more than the text.
    init(_ event: [String: Any], status: Int? = nil) {
        let body = event["error"] as? [String: Any]
        func field(_ name: String) -> String { body?[name] as? String ?? event[name] as? String ?? "" }
        let named = [field("code"), body?["type"] as? String ?? ""].first { !$0.isEmpty } ?? ""
        let plain = !named.isEmpty && named.utf8.count <= 40 &&
            named.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
        code = plain ? named : "unnamed"
        let text = (event["error"] as? String ?? field("message")).lowercased()
        func says(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if let status {
            kind = [401, 403].contains(status) ? .access : status == 429 ? .usage : .setup
            return
        }
        switch code {
        case "usage_limit_reached", "insufficient_quota": kind = .usage
        case "session_expired": kind = .expired
        case "invalid_session": kind = .setup
        case "forbidden", "unauthorized", "access_denied", "permission_denied", "not_entitled": kind = .access
        default:
            if says("awaiting results") { kind = .backlog }
            else if says("outstanding input") { kind = .unacknowledged }
            else if says("computer-profile event") { kind = .rejected }
            else if says("not entitled", "access denied", "permission denied", "not have access") { kind = .access }
            else { kind = .other }
        }
    }
    var note: String { "\(code) \(kind.rawValue)" }
    /// Only these can't recover by carrying on.
    var ends: Bool { kind == .usage || kind == .expired }
}

/// What the search for the pairing service established, apart from any one try.
struct FlightFinding: Equatable, Sendable {
    var last = FlightAttempt.at(.dial, .timeout)
    var cellularOnly = false
    var searched = false
    var answeredForAll = false
    var localNetworkDenied = false
    var developerMode: Bool? = nil
    var withoutWiFi = false
    /// The owner's own VPN carried the connection.
    var throughVPN = false
    /// Nothing answered before the last restart either.
    var restarted = false
}

extension FlightFault {
    /// Name the most useful cause. Developer Mode comes first because every
    /// later symptom can follow from it.
    static func opening(_ finding: FlightFinding) -> Self {
        let opening = finding.last.opening
        if finding.developerMode == false || opening == .developerMode { return .developerMode }
        switch opening {
        case .pairing: return .pairingRejected
        case .identity: return .identity
        case .locked: return .locked
        case .verification: return .verification
        case .listener, .transport: return .tunnel
        case .discovery: return .services
        case .refused, .unreachable, .timeout, .silent:
            if finding.cellularOnly { return .cellular }
            if finding.answeredForAll { return .occupied }
            if finding.localNetworkDenied && !finding.searched { return .localNetwork }
            return missing(finding)
        case .developerMode: return .developerMode
        case .ready, .local, .stopped: return .internalProblem
        }
    }
    /// No port answered. The first thing to try depends on the phone.
    private static func missing(_ finding: FlightFinding) -> Self {
        if finding.withoutWiFi { return .notFoundOffline }
        if finding.throughVPN { return .notFoundThroughVPN }
        if finding.restarted { return .notFoundAfterRestart }
        var fault = Self.notFound
        if finding.developerMode == nil { fault.steps.insert("Check that Developer Mode is on in **Settings › Privacy & Security**.", at: 0) }
        // A start from Control Center tries only the known ports.
        else if !finding.searched { fault.steps.insert("Tap **Try again** once more first.", at: 0) }
        return fault
    }
}
