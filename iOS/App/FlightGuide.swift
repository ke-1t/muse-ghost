import SwiftUI
import UIKit

/// Each screen follows a real setup milestone. Only the owner can approve
/// pairing, the loopback VPN, installation or Muse gadget pairing.
struct FlightGuide: View {
    @ObservedObject var model: FlightLive
    @ObservedObject var device: FlightModel
    let finish: () -> Void
    let test: () -> Void
    /// Opens Muse gadget pairing (BLE or Mac handoff JSON).
    let pairMuse: () -> Void
    @ObservedObject private var language = AppLanguageStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scenePhase) private var scene
    @State private var showingDetails = false
    @State private var recheck = false
    private var busy: Bool { device.pairing || device.busy || model.phase != .idle || model.signingIn }
    private var repair: Bool { model.needsPairing || device.repairSuggested }
    /// The latest failure from pairing, the tap test or the connection check.
    private var fault: FlightFault? { busy ? nil : device.fault ?? model.fault }
    private var report: String { device.fault != nil ? device.report : model.report }
    private var offer: Bool { model.supportStep == .offer && !busy && fault == nil }
    private var verified: Bool { !repair && model.readyForLogin && !busy && fault == nil }
    private var complete: Bool { verified && model.signedIn }
    private var step: Int { !device.paired || device.pairing || repair ? 1 : (verified || model.signingIn ? 3 : 2) }
    private var fresh: Bool { !device.paired && !busy && fault == nil }

    /// One screen: what is going on, and what to do about it.
    private struct Page: Equatable {
        var title: String
        var words = ""
        var steps = [String]()
        var now: Int?
        var note = ""
    }
    private var page: Page {
        if device.pairing && device.listed {
            return Page(title: GhostL10n.tr("Approve in Settings"), steps: Pairing.localizedSteps, now: nil)
        }
        if device.pairing || device.busy { return Page(title: GhostL10n.tr(device.title), words: GhostL10n.tr(device.info)) }
        if let fault { return Page(title: fault.localizedTitle, words: fault.localizedMessage, steps: fault.localizedSteps) }
        if repair && !busy {
            return Page(title: GhostL10n.tr("Pair this iPhone again"), words: GhostL10n.tr("iOS no longer accepts the saved pairing. Your Muse link stays paired."), steps: [GhostL10n.tr("Tap **Pair again**.")] + Pairing.localizedSteps)
        }
        if model.signingIn { return Page(title: GhostL10n.tr("Finish pairing"), words: GhostL10n.tr("Complete pairing, then come back here.")) }
        if model.supportStep.busy { return Page(title: GhostL10n.tr("Preparing your iPhone"), words: GhostL10n.tr("Keep MuseGhost open. This happens once.")) }
        if busy {
            if !model.todo.isEmpty {
                // The last step always turns the network on again.
                let online = model.todoNow == model.todo.count - 1
                return Page(title: GhostL10n.tr(online ? "Go back online" : "Go offline for a moment"), words: online ? "" : GhostL10n.tr("iOS can’t open its controls on cellular alone."), steps: model.todo.map { GhostL10n.tr($0) }, now: model.todoNow)
            }
            return Page(title: GhostL10n.tr("Checking your iPhone"), words: GhostL10n.tr("Keep WireGuard connected while this runs."), note: GhostL10n.tr(model.status))
        }
        if fresh {
            return Page(title: device.title.isEmpty ? GhostL10n.tr("Your iPhone,\nfor your Muse") : GhostL10n.tr(device.title),
                words: device.info.isEmpty ? GhostL10n.tr("Let your Muse see the screen, tap and type — no extra hardware.") : GhostL10n.tr(device.info),
                steps: [GhostL10n.tr("**Pair.** Approve MuseGhost in Settings."), GhostL10n.tr("**Check.** Make sure it can tap and type."), GhostL10n.tr("**Connect.** Pair this iPhone with Muse.")], now: 0,
                note: GhostL10n.tr("You need Wi-Fi. The pairing stays on this iPhone."))
        }
        if offer {
            return Page(title: GhostL10n.tr("One small download"), words: GhostL10n.tr("Apple’s control files let MuseGhost tap, type and switch apps. iOS needs them once."),
                note: GhostL10n.tr("20.5 MB from GitHub or jsDelivr. Apple gets device details to approve them."))
        }
        if complete { return Page(title: GhostL10n.tr("You’re all set"), words: GhostL10n.tr("Start MuseGhost, share your screen and let your Muse take it from there."), note: GhostL10n.tr("iOS asks for your screen and microphone every time. Risky steps always ask you first.")) }
        if verified {
            return Page(
                title: GhostL10n.tr("Pair with Muse"),
                words: GhostL10n.tr("Your iPhone is ready. Pair via MuseGhost for Mac (recommended), or over Bluetooth from a second phone running the Muse app."),
                note: GhostL10n.tr("Credentials stay in this iPhone’s device-only Keychain.")
            )
        }
        return Page(title: GhostL10n.tr("Check your iPhone"), words: GhostL10n.tr("Make sure MuseGhost can tap and type here."),
            steps: [GhostL10n.tr("Install **WireGuard** if needed, export **MuseGhost-Loopback.conf** in **Settings › Connection**, import it into **WireGuard** and turn it on."), GhostL10n.tr("Tap **Check connection**."), GhostL10n.tr("Keep MuseGhost open until it’s done.")],
            note: GhostL10n.tr("MuseGhost has no VPN of its own. Setup may download 20.5 MB and send device details to Apple."))
    }

    var body: some View {
        let page = page
        VStack(spacing: 0) {
            SetupBar(step: step, finished: complete).padding(.horizontal, 24).padding(.top, 14)
            Group {
                if fresh || complete {
                    // The first and the last page. Without the room they scroll.
                    ViewThatFits(in: .vertical) {
                        hero(page, cloud: 180)
                        hero(page, cloud: 104)
                        ScrollView { hero(page) }.scrollBounceBehavior(.basedOnSize).fadesBelow()
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    ScrollView { details(page) }.scrollBounceBehavior(.basedOnSize).fadesBelow()
                }
            }
            .id(page.title)
            .transition(.opacity)
            VStack(spacing: 8) {
                if busy && !model.supportStep.busy && page.now == nil || device.listed { waiting(page) }
                mainButton
                smaller.buttonStyle(FlightTextButton())
                if !type.isAccessibilitySize { footer(page.note) }
            }
            .frame(maxWidth: 480).padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 14)
        }
        .animation(reduced ? nil : .smooth(duration: 0.3), value: page.title)
        .sheet(
            isPresented: $showingDetails,
            onDismiss: {
                defer { recheck = false }
                if recheck && offer && scene == .active { model.checkConnection() }
            }
        ) {
            FlightPage(title: "The download", id: "flight.details.done", close: { showingDetails = false }) {
                FlightSection {
                    FlightRow(title: "What it is", note: "Apple’s Developer Disk Image. Use it only if you’re authorized to use Apple’s developer tools.", icon: "iphone")
                    FlightRow(title: "Where it comes from", note: "The doronz88 mirror on GitHub, or its copy on jsDelivr. Every file is checked against Xcode 27C47.", icon: "arrow.down")
                    FlightRow(title: "What Apple gets", note: "Device identifiers, to approve the files. Never your screen or microphone.", icon: "lock")
                    FlightRow(title: "Loopback VPN", note: "Keep WireGuard connected; the download and DNS go direct.", icon: "network")
                }
                Button(GhostL10n.tr("Check again")) {
                    recheck = true
                    showingDetails = false
                }
                .buttonStyle(FlightButton(.quiet)).accessibilityIdentifier("flight.recheck")
            }
            .presentationDetents(type.isAccessibilitySize ? [.large] : [.fraction(0.7), .large])
        }
    }

    private func hero(_ page: Page, cloud: CGFloat? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let cloud {
                Spacer(minLength: 20)
                FlightCloud(symbol: complete ? "checkmark" : nil, paused: true).modifier(FlightBob(on: scene == .active))
                    .frame(width: cloud, height: cloud).frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            }
            details(page)
        }
    }
    private func details(_ page: Page) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            FlightTitle(title: page.title, words: page.words)
            if let progress = model.supportStep.progress { preparing(model.checked ? 1 : progress) }
            if !page.steps.isEmpty {
                FlightSteps(steps: page.steps, now: page.now)
                    .accessibilityIdentifier(fault == nil ? "flight.steps" : "flight.fault.steps")
            }
            if device.pairing && device.listed { Pairing.Help() }
            if type.isAccessibilitySize { footer(page.note) }
        }
        .frame(maxWidth: 520).frame(maxWidth: .infinity)
        .padding(.horizontal, 24).padding(.top, 34).padding(.bottom, 20)
    }
    private func preparing(_ value: Double) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressView(value: value).progressViewStyle(SetupTrack())
                .accessibilityLabel(GhostL10n.tr("Setup progress")).accessibilityIdentifier("flight.preparation.progress")
                .animation(reduced ? nil : .easeOut(duration: 0.23), value: value)
            Text(verbatim: model.supportStep.words).font(.subheadline).foregroundStyle(FlightPalette.detail)
                .contentTransition(.opacity)
        }
    }
    private func waiting(_ page: Page) -> some View {
        HStack(spacing: 10) {
            ProgressView().tint(FlightPalette.detail)
            Text(verbatim: device.listed ? GhostL10n.tr("Waiting for your approval") : page.note.isEmpty ? GhostL10n.tr("One moment") : page.note)
        }
        .font(.subheadline).foregroundStyle(FlightPalette.detail).padding(.bottom, 8).accessibilityElement(children: .combine)
    }
    @ViewBuilder private func footer(_ note: String) -> some View {
        if !note.isEmpty && !busy {
            Text(verbatim: note).font(.footnote).foregroundStyle(FlightPalette.detail).lineSpacing(2)
                .multilineTextAlignment(type.isAccessibilitySize ? .leading : .center)
                .padding(.horizontal, type.isAccessibilitySize ? 0 : 12).padding(.top, 4).fixedSize(horizontal: false, vertical: true)
        }
    }
    @ViewBuilder private var smaller: some View {
        if let fault {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 22) { choices(fault) }
                VStack(spacing: 0) { choices(fault) }
            }
        } else if repair && !busy {
            Button(GhostL10n.tr("Check again"), action: check).accessibilityIdentifier("flight.recheck")
        } else if complete {
            Button(GhostL10n.tr("Test one tap"), action: test).accessibilityIdentifier("flight.guide.tap")
        } else if offer {
            Button(GhostL10n.tr("About this download")) { showingDetails = true }.accessibilityIdentifier("flight.details")
        }
    }
    @ViewBuilder private func choices(_ fault: FlightFault) -> some View {
        Group {
            if fault.fix == .appSettings {
                Button(GhostL10n.tr("Try again")) { device.paired ? check() : device.pair() }.accessibilityIdentifier("flight.recheck")
            } else if device.paired && fault.fix != .retry && fault.fix != .prepare {
                Button(GhostL10n.tr("Check again"), action: check).accessibilityIdentifier("flight.recheck")
            }
            FaultDetailsButton(fault: fault, report: report)
        }
        .lineLimit(1).fixedSize()
    }
    @ViewBuilder private var mainButton: some View {
        if busy {
            if model.supportStep == .installing || model.phase == .stopping {
                Color.clear.frame(height: 58).accessibilityHidden(true)
            } else {
                button("Cancel", "stop", .quiet) {
                    if device.pairing || device.busy {
                        device.stop()
                    } else if model.signingIn {
                        model.cancelSignIn()
                    } else {
                        model.stop()
                    }
                }
            }
        } else if let fault, fault.fix != .none {
            switch fault.fix {
            case .pair: button("Pair again", "repair", action: device.pair)
            case .appSettings: button("Open Settings", "settings.open", action: AppSettings.open)
            case .signIn: button("Pair with Muse", "connect", action: pairMuse)
            case .prepare where model.supportStep == .offer:
                button("Try again", "prepare", action: model.prepareControls)
            default:
                if device.paired { button("Try again", "verify", action: check) }
                else { button("Pair this iPhone", "pair", action: device.pair) }
            }
        } else if repair {
            button("Pair again", "repair", action: device.pair)
        } else if !device.paired {
            button("Pair this iPhone", "pair", action: device.pair)
        } else if offer {
            button("Download and install", "prepare", action: model.prepareControls)
        } else if !verified {
            button("Check connection", "verify", action: check)
        } else if !model.signedIn {
            button("Pair with Muse", "connect", action: pairMuse)
        } else {
            button("Done", "finish", action: finish)
        }
    }
    private func check() {
        device.repairSuggested = false
        device.dismissFault()
        model.checkConnection()
    }
    private func button(_ label: LocalizedStringKey, _ id: String, _ tone: FlightButton.Tone = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(label, bundle: language.bundle) }.buttonStyle(FlightButton(tone)).accessibilityIdentifier("flight." + id)
    }
}

/// Everything about approving MuseGhost in Settings, for setup and Help.
enum Pairing {
    static let steps = ["Open **Settings › Privacy & Security**.", "At the bottom, tap **Developer Mode**.", "Choose **MuseGhost** and approve."]
    static var localizedSteps: [String] { steps.map { GhostL10n.tr($0) } }
    static let missing = "Wait 10 seconds with MuseGhost open. Then close Settings from the app switcher and open it again."
    static let restart = "Restart, unlock and tap **Turn On**. Then open MuseGhost and pair again."

    struct Help: View {
        @ObservedObject private var language = AppLanguageStore.shared
        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                line("No Developer Mode?", GhostL10n.tr(missing))
                line("Asked to restart?", GhostL10n.tr(restart))
            }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading).flightCard()
        }
        private func line(_ title: LocalizedStringKey, _ words: String) -> some View {
            VStack(alignment: .leading, spacing: 3) {
                Text(title, bundle: language.bundle).font(.subheadline.weight(.semibold))
                Text(FlightSteps.styled(words)).font(.subheadline).foregroundStyle(FlightPalette.detail).lineSpacing(2)
            }
            .fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
        }
    }
}

/// How much of setup is left, at a glance.
private struct SetupBar: View {
    let step: Int
    let finished: Bool
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...3, id: \.self) { index in
                Capsule().fill(finished || index <= step ? FlightPalette.ink : FlightPalette.line).frame(height: 3)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(finished ? GhostL10n.tr("Setup complete") : GhostL10n.format("Step %d of 3", step))
    }
}

/// Keep a single native progress element. The track itself is decoration.
struct SetupTrack: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        Capsule().fill(FlightPalette.line)
            .overlay(alignment: .leading) {
                GeometryReader { track in
                    Capsule().fill(FlightPalette.ink).frame(width: track.size.width * (configuration.fractionCompleted ?? 0))
                }
            }
            .frame(height: 6)
    }
}
