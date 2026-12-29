import AVFAudio
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// What to do once the page has closed. Setup needs the screen to itself.
enum SettingsStep { case signIn, pair, test, check, guide, forget }

/// How answers sound. Kept on this phone.
enum SpeechChoice {
    static let speaks = "flight.speaks", better = "flight.betterVoice", listens = "flight.listensWhileSpeaking"
    static var aloud: Bool { UserDefaults.standard.bool(forKey: speaks) }
    /// The microphone stays open while MuseGhost speaks.
    static var open: Bool { UserDefaults.standard.object(forKey: listens) as? Bool ?? true }
}

struct SettingsPage: View {
    let paired: Bool
    let signedIn: Bool
    let canSignIn: Bool
    let brain: Brain
    let use: (Brain) -> Void
    let go: (SettingsStep) -> Void
    let signOut: () -> Void
    let close: () -> Void
    @Environment(\.scenePhase) private var scene
    @ObservedObject private var language = AppLanguageStore.shared
    @State private var microphone = AVAudioApplication.shared.recordPermission
    @State private var alerts: UNAuthorizationStatus?
    @State private var leaving = false
    @AppStorage(SpeechChoice.speaks) private var speaks = false
    @AppStorage(SpeechChoice.listens) private var listens = true
    /// iOS hasn't asked yet, or hasn't said.
    private var unknown: Bool { alerts == nil || alerts == .notDetermined }
    private var muted: Bool { microphone == .denied }
    private var silent: Bool { !unknown && alerts != .authorized }

    var body: some View {
        FlightPage(title: "Settings", large: true, close: close) {
            // Only what still needs the owner. Usually nothing.
            if !paired || !signedIn || muted || silent {
                FlightSection(title: "To do") {
                    if !paired { Fix(title: "Pair this iPhone", icon: "iphone", id: "settings.pair") { go(.pair) } }
                    if !signedIn { Fix(title: LocalizedStringKey(brain.missing), icon: "link.badge.plus", id: "account") { go(canSignIn ? .signIn : paired ? .guide : .pair) } }
                    if muted { Fix(title: "Turn on the microphone", icon: "mic", leaves: true, id: "settings.mic", action: AppSettings.open) }
                    if silent {
                        Fix(title: "Turn on notifications", note: "So \(brain.name) can ask before risky steps", icon: "bell", leaves: true, id: "notifications",
                            action: AppSettings.notifications)
                    }
                }
            }
            FlightSection {
                NavigationLink { YourAIPage(brain: brain, use: use) } label: {
                    FlightRow(title: "Your AI", icon: "sparkles") { RowArrow(value: LocalizedStringKey(brain.title)) }
                }
                .buttonStyle(RowButton()).accessibilityIdentifier("settings.brain")
                LanguageChoice()
                KeyboardChoice()
                Switch(title: "Speak replies", icon: "speaker.wave.2", on: $speaks).accessibilityIdentifier("flight.speak")
                if speaks { Switch(title: "Listen while speaking", icon: "ear", on: $listens) }
            }
            .task(id: speaks) { if speaks { BetterVoice.shared.get() } }
            FlightSection(title: "Start from any app") {
                ForEach(StartWay.allCases) { way in
                    NavigationLink { StartWayPage(way: way) } label: { FlightRow(title: way.name, icon: way.icon) { RowArrow() } }
                        .buttonStyle(RowButton()).accessibilityIdentifier("flight.start." + way.rawValue)
                }
            }
            FlightSection(title: "Help") {
                NavigationLink { ConnectionPage(paired: paired, go: go) } label: { FlightRow(title: "Connection", icon: "antenna.radiowaves.left.and.right") { RowArrow(value: paired ? "Paired" : nil) } }
                    .buttonStyle(RowButton()).accessibilityIdentifier("settings.connection")
                Outside(title: "Fix a problem", icon: "wrench.and.screwdriver", link: FlightFault.guide)
            }
            FlightSection(title: "About") {
                Outside(title: "MuseGhost on GitHub", icon: "chevron.left.forwardslash.chevron.right", link: MuseInfo.repo)
                Outside(title: "Upstream: Mobile Dive", icon: "arrow.triangle.branch", link: MuseInfo.upstream)
                Outside(title: "License (Apache-2.0)", icon: "doc.text", link: MuseInfo.license)
            }
            if signedIn, brain != .phone {
                FlightSection {
                    Button { leaving = true } label: { FlightRow(title: "Unpair \(brain.account)", icon: "rectangle.portrait.and.arrow.right") }
                        .buttonStyle(RowButton()).accessibilityIdentifier("flight.logout")
                        .confirmationDialog(GhostL10n.tr("Unpair this iPhone from Muse?"), isPresented: $leaving, titleVisibility: .visible) {
                            Button(GhostL10n.tr("Unpair"), role: .destructive, action: signOut)
                        } message: {
                            Text(verbatim: GhostL10n.tr("Muse won’t be able to reach this iPhone until you pair again."))
                        }
                }
            }
            Text(verbatim: GhostL10n.format("MuseGhost %@\nFork of PallavAg/mobile-dive (Apache-2.0).\nUnofficial community project — not affiliated with Meta, Apple or OpenAI.", Bundle.main.version))
                .font(.footnote).foregroundStyle(FlightPalette.detail).lineSpacing(3)
                .multilineTextAlignment(.center).frame(maxWidth: .infinity).textSelection(.enabled)
        }
        .task(id: scene) {
            guard scene == .active else { return }
            microphone = AVAudioApplication.shared.recordPermission
            alerts = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }
}

/// Something the owner still has to do, one tap away.
private struct Fix: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    let icon: String
    var leaves = false
    let id: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { FlightRow(title: title, note: note, icon: icon) { RowArrow(leaves: leaves) } }
            .buttonStyle(RowButton()).accessibilityIdentifier("flight." + id)
    }
}

private struct WireGuardConfigExport: Transferable, Sendable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: UTType(filenameExtension: "conf") ?? .data) { _ in
            let text = try GhostWireGuard.shared.configText()
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(GhostWireGuard.configFileName)
            try Data(text.utf8).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// The link between MuseGhost and this iPhone, and what to try when it fails.
struct ConnectionPage: View {
    let paired: Bool
    let go: (SettingsStep) -> Void
    @ObservedObject private var muse = GhostLink.shared
    @ObservedObject private var language = AppLanguageStore.shared
    @State private var removing = false
    @State private var unpairingMuse = false

    private var museBadge: String {
        if muse.connected { return GhostL10n.tr("Connected") }
        if muse.connecting { return GhostL10n.tr("Connecting") }
        return GhostL10n.tr(muse.paired ? "Paired" : "Not paired")
    }

    private var museNote: String {
        muse.nodeId.isEmpty ? muse.status : "\(muse.nodeId) · \(muse.status)"
    }

    var body: some View {
        ChoicePage(title: "Connection") {
            FlightSection(footer: paired ? "Checks need WireGuard (MuseGhost-Loopback) connected." : nil) {
                if paired {
                    step("Check connection", "checkmark.circle", id: "check", .check)
                    step("Test one tap", "hand.tap", id: "test", .test)
                }
                step("Setup guide", "list.number", id: "guide", .guide)
            }
            FlightSection(
                title: "Muse",
                footer: muse.paired
                    ? "Credentials stay in this iPhone’s device-only Keychain."
                    : "Pair via MuseGhost for Mac (recommended), or over Bluetooth from a second phone running the Muse app."
            ) {
                FlightRow(
                    title: "Muse link",
                    note: "\(museNote)",
                    icon: muse.connected ? "bolt.horizontal.fill" : "bolt.horizontal"
                ) {
                    Text(verbatim: museBadge)
                        .font(.subheadline)
                        .foregroundStyle(muse.connected ? FlightPalette.good : FlightPalette.detail)
                }
                .accessibilityIdentifier("flight.muse.status")
                if muse.paired {
                    Button {
                        if muse.active { muse.disconnect(userInitiated: true) } else { muse.connect() }
                    } label: {
                        FlightRow(
                            title: muse.active ? "Disconnect Muse" : "Connect to Muse",
                            icon: muse.active ? "xmark.circle" : "play.circle"
                        )
                    }
                    .buttonStyle(RowButton())
                    .accessibilityIdentifier("flight.muse.toggle")
                    Button { unpairingMuse = true } label: {
                        FlightRow(title: "Unpair Muse", icon: "trash").foregroundStyle(FlightPalette.stop)
                    }
                    .buttonStyle(RowButton())
                    .accessibilityIdentifier("flight.muse.unpair")
                    .confirmationDialog(GhostL10n.tr("Unpair from Muse?"), isPresented: $unpairingMuse, titleVisibility: .visible) {
                        Button(GhostL10n.tr("Unpair"), role: .destructive) { muse.unpair() }
                    } message: {
                        Text(verbatim: GhostL10n.tr("Muse won’t be able to reach this iPhone until you pair again."))
                    }
                } else {
                    NavigationLink { GhostPairingPage(link: muse) } label: {
                        FlightRow(title: "Pair with Muse", note: "MuseGhost for Mac (recommended) or Bluetooth", icon: "link.badge.plus") {
                            RowArrow()
                        }
                    }
                    .buttonStyle(RowButton())
                    .accessibilityIdentifier("flight.muse.pair")
                }
            }
            FlightSection(footer: "Install the official WireGuard app, import MuseGhost-Loopback.conf and turn it on. Keys are unique to this iPhone; DNS and other traffic stay untouched.") {
                FlightRow(title: "WireGuard", note: "Loopback VPN for 10.7.0.1 only", icon: "network") { EmptyView() }
                ShareLink(
                    item: WireGuardConfigExport(),
                    preview: SharePreview(GhostWireGuard.configFileName)
                ) {
                    FlightRow(title: "Export WireGuard config", note: "MuseGhost-Loopback.conf", icon: "square.and.arrow.up") {
                        RowArrow()
                    }
                }
                .buttonStyle(RowButton())
                .accessibilityIdentifier("flight.wireguard.export")
            }
            if paired {
                FlightSection(footer: "Pair again if iOS stops accepting this iPhone.") {
                    step("Pair again", "link", id: "settings.repair", .pair)
                    Button { removing = true } label: { FlightRow(title: "Remove pairing", icon: "trash").foregroundStyle(FlightPalette.stop) }
                        .buttonStyle(RowButton()).accessibilityIdentifier("flight.forget")
                        .confirmationDialog(GhostL10n.tr("Remove the pairing?"), isPresented: $removing, titleVisibility: .visible) {
                            Button(GhostL10n.tr("Remove pairing"), role: .destructive) { go(.forget) }
                        } message: {
                            Text(verbatim: GhostL10n.tr("Muse can’t control this iPhone until you pair again."))
                        }
                }
            }
        }
    }
    private func step(_ title: LocalizedStringKey, _ icon: String, id: String, _ step: SettingsStep) -> some View {
        Button { go(step) } label: { FlightRow(title: title, icon: icon) { RowArrow() } }
            .buttonStyle(RowButton()).accessibilityIdentifier("flight." + id)
    }
}

/// Modal sheet wrapper for Muse pairing (launched from setup guide or home screen).
struct GhostPairingSheet: View {
    @ObservedObject var link: GhostLink
    let close: () -> Void
    var body: some View {
        FlightPage(title: "Pair with Muse", id: "flight.muse.done", close: close) {
            GhostPairingSections(link: link, onPairedDone: close)
        }
    }
}

/// Pushed pairing surface inside Settings → Connection.
private struct GhostPairingPage: View {
    @ObservedObject var link: GhostLink
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ChoicePage(title: "Pair with Muse") {
            GhostPairingSections(link: link, onPairedDone: { dismiss() })
        }
    }
}

/// Minimal pairing surface for Muse Community Pairing v5 (BLE peripheral or Mac handoff).
private struct GhostPairingSections: View {
    @ObservedObject var link: GhostLink
    let onPairedDone: () -> Void
    @ObservedObject private var language = AppLanguageStore.shared
    @StateObject private var ble = GhostBLEPeripheral()
    @State private var sdkToken = ""
    @State private var pairingJSON = ""
    @State private var importError: String?
    @State private var showingQRScanner = false

    private func importPairingJSON(_ text: String) {
        if let error = link.importPairingJSON(text) {
            importError = error
        } else {
            importError = nil
            pairingJSON = ""
            ble.stop()
            link.connect()
            onPairedDone()
        }
    }

    var body: some View {
        Group {
            FlightSection(
                title: "Method 1: Via MuseGhost for Mac (Recommended)",
                footer: "Choose either Method 1 or Method 2. Pairing credentials stay only in this iPhone’s Keychain.",
                inset: 18
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: GhostL10n.tr("1. Issue an SDK token at gadgets.muse.ai.\n2. Open MuseGhost on your Mac, choose Export iPhone Pairing JSON, and enter the token there (not on this iPhone).\n3. In the Muse app, open Settings › Devices › Developer mode › Allow community devices, tap Add Device, choose MG-ios, and pick Use current connection.\n4. Copy the pairing JSON shown in MuseGhost on your Mac and paste it below.\n5. Tap Save pairing."))
                        .font(.footnote)
                        .foregroundStyle(FlightPalette.detail)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    SecureField(GhostL10n.tr("Paste pairing JSON from MuseGhost for Mac"), text: $pairingJSON)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(FlightPalette.soft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityIdentifier("flight.muse.json")
                    Button(GhostL10n.tr("Save pairing")) {
                        importPairingJSON(pairingJSON)
                    }
                    .buttonStyle(FlightButton())
                    .disabled(pairingJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("flight.muse.import")
                    Text(verbatim: GhostL10n.tr("Or scan a pairing QR code (such as from Muse Pair)."))
                        .font(.footnote)
                        .foregroundStyle(FlightPalette.detail)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        importError = nil
                        ble.stop()
                        showingQRScanner = true
                    } label: {
                        Label(GhostL10n.tr("Scan QR code"), systemImage: "qrcode.viewfinder")
                    }
                    .buttonStyle(FlightButton(.quiet))
                    .accessibilityIdentifier("flight.muse.qr")
                    if let importError {
                        Text(verbatim: importError)
                            .font(.footnote)
                            .foregroundStyle(FlightPalette.stop)
                    }
                }
                .padding(18)
            }
            FlightSection(
                title: "Method 2: Bluetooth (second phone)",
                footer: "Get an mgst_… token at gadgets.muse.ai, enter it above and tap Start Bluetooth pairing. On a second phone running the Muse app, enable Settings › Devices › Developer mode › Allow community devices, tap Add Device, choose \(GhostBLEPeripheral.advertisedName), and pick “Use current connection” for Wi-Fi.",
                inset: 18
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: GhostL10n.tr("For Method 2 only (without a Mac). If using Method 1, do not enter your SDK token here — enter it in MuseGhost on your Mac."))
                        .font(.footnote)
                        .foregroundStyle(FlightPalette.detail)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    SecureField(GhostL10n.tr("Method 2 only: SDK token (mgst_…)"), text: $sdkToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(FlightPalette.soft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .disabled(ble.isRunning)
                        .accessibilityIdentifier("flight.muse.token")
                    if ble.isRunning {
                        Button(GhostL10n.tr("Stop pairing")) { ble.stop() }
                            .buttonStyle(FlightButton(.quiet))
                            .accessibilityIdentifier("flight.muse.ble.stop")
                    } else {
                        Button(GhostL10n.tr("Start Bluetooth pairing")) {
                            importError = nil
                            ble.start(sdkToken: sdkToken)
                        }
                        .buttonStyle(FlightButton(.quiet))
                        .disabled(sdkToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("flight.muse.ble.start")
                    }
                    bleStatus
                }
                .padding(18)
            }
        }
        .onAppear {
            ble.onPaired = { record in
                let error = link.importPairingRecord(record)
                if error == nil {
                    sdkToken = ""
                    link.connect()
                }
                return error
            }
        }
        .onChange(of: ble.phase) { _, phase in
            guard case .paired = phase else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(1400))
                onPairedDone()
            }
        }
        .onDisappear {
            ble.stop()
        }
        .sheet(isPresented: $showingQRScanner) {
            GhostQRScannerSheet { scannedJSON in
                showingQRScanner = false
                importPairingJSON(scannedJSON)
            }
        }
    }

    @ViewBuilder private var bleStatus: some View {
        switch ble.phase {
        case .idle:
            EmptyView()
        case .starting:
            HStack(spacing: 8) {
                ProgressView()
                Text(verbatim: GhostL10n.tr("Starting Bluetooth…")).font(.footnote).foregroundStyle(FlightPalette.detail)
            }
        case .advertising:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(verbatim: GhostL10n.format("Advertising as %@…", GhostBLEPeripheral.advertisedName))
                        .font(.footnote).foregroundStyle(FlightPalette.detail)
                }
                if ble.showRecoveryHint {
                    Text(verbatim: GhostL10n.tr("Still waiting. Check that Allow community devices is enabled in the Muse app and Bluetooth is on."))
                        .font(.footnote).foregroundStyle(FlightPalette.detail)
                }
            }
        case .connected:
            HStack(spacing: 8) {
                ProgressView()
                Text(verbatim: GhostL10n.tr("Connected to Muse app. Choose “Use current connection” when asked for Wi-Fi."))
                    .font(.footnote).foregroundStyle(FlightPalette.detail)
            }
        case .paired(let nodeId):
            Text(verbatim: GhostL10n.format("Paired (%@).", nodeId))
                .font(.footnote).foregroundStyle(FlightPalette.good)
        case .failed(let message):
            Text(verbatim: message)
                .font(.footnote).foregroundStyle(FlightPalette.stop)
        }
    }
}

private struct LanguageChoice: View {
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        NavigationLink { LanguagePage() } label: {
            FlightRow(title: "Language", icon: "globe") {
                RowArrow(value: LocalizedStringKey(language.selection.displayName))
            }
        }
        .buttonStyle(RowButton()).accessibilityIdentifier("settings.language")
    }
}

struct LanguagePage: View {
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        ChoicePage(title: "Language") {
            FlightSection(footer: "Changes apply immediately without restarting.") {
                ForEach(AppLanguage.allCases) { option in
                    Button {
                        language.select(option)
                    } label: {
                        HStack(spacing: 12) {
                            Text(verbatim: option.displayName).font(.body)
                            Spacer()
                            if option == language.selection {
                                Image(systemName: "checkmark").font(.body.weight(.semibold))
                            }
                        }
                        .padding(.horizontal, 18).padding(.vertical, 14).frame(minHeight: 54).contentShape(Rectangle())
                    }
                    .buttonStyle(RowButton())
                    .accessibilityAddTraits(option == language.selection ? .isSelected : [])
                    .accessibilityIdentifier("settings.language." + option.rawValue)
                }
            }
        }
    }
}

private struct KeyboardChoice: View {
    @AppStorage(TypingLayout.preference) private var selected = TypingLayout.defaultID
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        NavigationLink { KeyboardPage(selected: $selected) } label: {
            FlightRow(title: "Keyboard", icon: "keyboard") { RowArrow(value: LocalizedStringKey(TypingLayout.selected(selected).name)) }
        }
        .buttonStyle(RowButton()).accessibilityIdentifier("flight.keyboard")
    }
}

struct KeyboardPage: View {
    @Binding var selected: String
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var language = AppLanguageStore.shared
    private var found: [TypingLayout] {
        TypingLayout.layouts.filter { query.isEmpty || $0.name.localizedStandardContains(query) || $0.id.hasPrefix(query.lowercased()) }
    }
    var body: some View {
        List {
            if query.isEmpty {
                Section { choice(.screen) } footer: { Text(verbatim: GhostL10n.tr("Taps the keys you see. Slower, but works in any language.")) }
            }
            Section(GhostL10n.tr("Match your iPhone’s keyboard")) { ForEach(found) { choice($0) } }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background { FlightPalette.ground.ignoresSafeArea() }
        .navigationTitle(GhostL10n.tr("Keyboard")).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: GhostL10n.tr("Find a layout"))
    }
    private func choice(_ layout: TypingLayout) -> some View {
        Button {
            selected = layout.id
            dismiss()
        } label: {
            HStack {
                Text(verbatim: layout.id == TypingLayout.screen.id ? GhostL10n.tr(layout.name) : layout.name)
                Spacer()
                if layout.id == selected { Image(systemName: "checkmark").font(.body.weight(.semibold)) }
            }
            .contentShape(Rectangle())
        }
        .listRowBackground(FlightPalette.surface).listRowSeparatorTint(FlightPalette.line)
        .accessibilityAddTraits(layout.id == selected ? .isSelected : [])
    }
}

struct Switch: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    var icon: String?
    @Binding var on: Bool
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        FlightRow(title: title, note: note, icon: icon) {
            Toggle(isOn: $on) { Text(title, bundle: language.bundle) }.labelsHidden().tint(FlightPalette.good)
        }
    }
}

private struct Outside: View {
    let title: LocalizedStringKey
    let icon: String
    let link: URL
    var body: some View {
        Link(destination: link) { FlightRow(title: title, icon: icon) { RowArrow(leaves: true) } }.buttonStyle(RowButton())
    }
}

private extension Bundle {
    var version: String {
        let read = { (key: String) in self.object(forInfoDictionaryKey: key) as? String ?? "" }
        return "\(read("CFBundleShortVersionString")) (\(read("CFBundleVersion")))"
    }
}
