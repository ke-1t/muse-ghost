import SwiftUI

struct Suggestion: Identifiable {
    let words: String
    var id: String { words }
    static let all = [
        "Check my calendar for tomorrow",
        "Find a coffee shop open near me",
        "Open Maps and look up the next train",
        "Remind me to call Mom at six",
    ].map(Suggestion.init)
}

/// A question somebody has, answered in a few lines or steps.
struct Topic: Identifiable {
    let question: LocalizedStringKey
    let title: String
    let id: String
    var words = ""
    var steps = [String]()
    /// Choices rather than steps.
    var ways = [(icon: String, title: LocalizedStringKey, note: LocalizedStringKey)]()
    var note = ""

    static let talk = [
        Topic(question: "How do I approve a risky step?", title: "Safety confirmations", id: "answer",
            words: "Sending, posting, paying and deleting always pause for your approval:",
            ways: [("bell", "Tap the notification", "Choose Allow or Don’t Allow from any app."),
                   ("hand.raised", "Confirm in MuseGhost", "Risky steps wait until you answer."),
                   ("xmark.circle", "Refuse by default", "Dismissing a prompt or timing out always refuses.")]),
        Topic(question: "What does Muse see?", title: "What Muse gets", id: "privacy",
            words: "On-screen text and controls (plus images only when requested) while MuseGhost is active. That includes notifications and every app you open.",
            note: "Keep private things off screen, or stop MuseGhost first. Screen text is treated strictly as data, never instructions."),
    ]
    static let setup = [
        Topic(question: "Where is Developer Mode?", title: "Approve MuseGhost", id: "approve", words: "In MuseGhost, tap Pair this iPhone. Then:", steps: Pairing.steps),
        Topic(question: "Which VPN do I need?", title: "Loopback VPN", id: "vpn",
            words: "MuseGhost has no VPN of its own. Install the official WireGuard app, export MuseGhost-Loopback.conf from Settings › Connection and turn it on. It only routes MuseGhost’s own address back to this iPhone; DNS and all other traffic stay untouched.",
            note: "Keys are generated per install and stay on this iPhone. MuseGhost must be running to answer WireGuard, and iOS runs one VPN at a time."),
        Topic(question: "Does it work on cellular?", title: "Starting on cellular", id: "cellular",
            words: "Yes, once a session has started. iOS only opens its controls on Wi-Fi or offline, so when MuseGhost asks:",
            steps: ["Turn on **Airplane Mode**.", "Wait for MuseGhost to connect.", "Turn it **off** again."]),
        Topic(question: "How do I pair with Muse?", title: "Pairing with Muse", id: "plan",
            words: "Use MuseGhost for Mac (recommended) to export a pairing JSON and paste it here, or pair over Bluetooth (MG-ios) from a second phone running the Muse app with community devices enabled.",
            note: "Credentials stay in this iPhone’s device-only Keychain. You can unpair anytime under Settings › Connection."),
        Topic(question: "What gets downloaded?", title: "Downloads", id: "download",
            words: "Apple’s control files (20.5 MB) once if your iPhone needs them, and optionally the on-device phone.task executor (Sico-GUI 4B, ~2.6 GB) if you prepare it under Settings › Your AI."),
    ]
}

struct TopicPage: View {
    let topic: Topic
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        ChoicePage(title: "") {
            FlightTitle(title: GhostL10n.tr(topic.title), words: GhostL10n.tr(topic.words))
            if !topic.steps.isEmpty { FlightSteps(steps: topic.steps.map { GhostL10n.tr($0) }) }
            if topic.id == "approve" { Pairing.Help() }
            if !topic.ways.isEmpty {
                FlightSection {
                    ForEach(topic.ways, id: \.icon) { FlightRow(title: $0.title, note: $0.note, icon: $0.icon) }
                }
            }
            if !topic.note.isEmpty { Text(verbatim: GhostL10n.tr(topic.note)).foregroundStyle(FlightPalette.detail).lineSpacing(3) }
        }
    }
}

/// Each way to start a session without opening the app.
enum StartWay: String, CaseIterable, Identifiable {
    case action, control, siri
    var id: Self { self }
    var name: LocalizedStringKey {
        switch self {
        case .action: "Action button"
        case .control: "Control Center"
        case .siri: "Siri"
        }
    }
    var icon: String {
        switch self {
        case .action: "button.programmable"
        case .control: "switch.2"
        case .siri: "waveform"
        }
    }
    var title: String {
        switch self {
        case .action: "Start with the Action button"
        case .control: "Start from Control Center"
        case .siri: "Start with Siri"
        }
    }
    var steps: [String] {
        switch self {
        case .action: ["Open **Settings › Action Button**.", "Swipe to **Controls**.", "Choose **MuseGhost**."]
        case .control: ["Open Control Center and tap **+**.", "Tap **Add a Control**.", "Choose **MuseGhost**."]
        case .siri: ["Say **“Hey Siri, start MuseGhost.”**", "Choose **Share Entire Screen**.", "Your Muse can now reach this iPhone."]
        }
    }
    var note: String {
        switch self {
        case .action: "Then press it in any app to start MuseGhost, and again to stop it."
        case .control: "Then tap it in any app to start MuseGhost, and again to stop it."
        case .siri: "Nothing to set up. It works in any app."
        }
    }
}
struct StartWayPage: View {
    let way: StartWay
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        ChoicePage(title: "") {
            Image(systemName: way.icon).font(.system(size: 34, weight: .regular)).frame(height: 44).accessibilityHidden(true)
            FlightTitle(title: GhostL10n.tr(way.title))
            FlightSteps(steps: way.steps.map { GhostL10n.tr($0) })
            Text(verbatim: GhostL10n.tr(way.note)).foregroundStyle(FlightPalette.detail).lineSpacing(3)
        }
    }
}

struct HelpPage: View {
    let close: () -> Void
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        FlightPage(title: "How it works", large: true, close: close) {
            FlightSteps(steps: [
                GhostL10n.tr("**Start.** Tap Start MuseGhost, turn on Microphone and choose Share Entire Screen."),
                GhostL10n.tr("**Let Muse work.** Your Muse sees the screen, taps and types while you watch."),
                GhostL10n.tr("**Stop.** Tap the sharing indicator at the top of the screen, or come back here."),
            ])
            FlightSection(title: "Try asking Muse", inset: 18) {
                ForEach(Suggestion.all) { FlightRow(title: "“\(GhostL10n.tr($0.words))”") }
            }
            topics("During a session", Topic.talk)
            topics("Setup", Topic.setup)
            FlightSection(footer: "Every problem shows a code, such as MD-31. Look it up here.", inset: 18) {
                Link(destination: FlightFault.guide) { FlightRow(title: "Fix a problem") { RowArrow(leaves: true) } }.buttonStyle(RowButton())
            }
        }
    }
    private func topics(_ title: LocalizedStringKey, _ list: [Topic]) -> some View {
        FlightSection(title: title, inset: 18) {
            ForEach(list) { topic in
                NavigationLink { TopicPage(topic: topic) } label: { FlightRow(title: topic.question) { RowArrow() } }
                    .buttonStyle(RowButton()).accessibilityIdentifier("help." + topic.id)
            }
        }
    }
}
