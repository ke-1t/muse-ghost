// MuseGhost for Mac: compact SwiftUI window + menu-bar app for pairing,
// connection control, TCC permission status, and Safety Gate confirmation.
// Apache-2.0.
import AppKit
import SwiftUI

@main
struct MuseGhostMacApp: App {
    @StateObject private var controller = GhostMacController()
    @StateObject private var language = AppLanguageStore.shared

    var body: some Scene {
        Window("MuseGhost", id: "main") {
            MacMainView(controller: controller)
                .environment(\.locale, language.locale)
        }
        .defaultSize(width: 440, height: 670)
        .windowResizability(.contentMinSize)

        Settings {
            MacSettingsView()
                .environment(\.locale, language.locale)
        }

        MenuBarExtra {
            MacMenuBarContent(controller: controller)
                .environment(\.locale, language.locale)
        } label: {
            if controller.pendingAsk != nil {
                Label(GhostL10n.tr("MuseGhost — Action Needed"), systemImage: "exclamationmark.shield.fill")
            } else {
                Label("MuseGhost", image: "MenuBarGhost")
            }
        }
    }
}

/// Warm paper and ink palette shared with the iOS app.
private enum MacPalette {
    static let ground = shade(0xF8F7F4)
    static let surface = shade(0xFFFFFF)
    static let soft = shade(0xEDEBE6)
    static let line = shade(0xE8E6E1)
    static let ink = shade(0x151413)
    static let detail = shade(0x6A6762)
    static let good = shade(0x0E7A55)
    static let stop = shade(0xD6301F)

    private static func shade(_ hex: UInt32) -> Color {
        Color(
            red: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

private struct MacPaperGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            configuration.label
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MacPalette.detail)
            configuration.content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(
                    MacPalette.surface,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(MacPalette.line, lineWidth: 1)
                )
        }
    }
}

private struct MacMenuBarContent: View {
    @ObservedObject var controller: GhostMacController
    @ObservedObject private var language = AppLanguageStore.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(verbatim: controller.link.status)
        if !controller.allPermissionsGranted {
            Text(verbatim: missingPermissionsSummary)
        }
        Divider()
        if controller.pendingAsk != nil {
            Button(GhostL10n.tr("Review Safety Confirmation…")) {
                bringMainWindowToFront()
            }
            Divider()
        }
        if controller.link.paired {
            Button(GhostL10n.tr(controller.link.active ? "Disconnect" : "Connect to Muse")) {
                if controller.link.active {
                    controller.disconnect()
                } else {
                    controller.connect()
                }
            }
        }
        Button(GhostL10n.tr("Open MuseGhost")) {
            bringMainWindowToFront()
        }
        Menu(GhostL10n.tr("Language")) {
            ForEach(AppLanguage.allCases) { option in
                Button {
                    language.select(option)
                } label: {
                    if option == language.selection {
                        Label(option.displayName, systemImage: "checkmark")
                    } else {
                        Text(verbatim: option.displayName)
                    }
                }
            }
        }
        Divider()
        Button(GhostL10n.tr("Quit MuseGhost")) {
            controller.clearIPhoneExport()
            controller.disconnect()
            NSApplication.shared.terminate(nil)
        }
        .onAppear {
            controller.onNeedWindow = {
                openWindow(id: "main")
            }
        }
    }

    private var missingPermissionsSummary: String {
        var missing = [String]()
        if !controller.screenRecordingGranted { missing.append(GhostL10n.tr("Screen Recording")) }
        if !controller.accessibilityGranted { missing.append(GhostL10n.tr("Accessibility")) }
        return GhostL10n.format("Missing: %@", missing.joined(separator: ", "))
    }

    private func bringMainWindowToFront() {
        openWindow(id: "main")
        NSApp.activate()
        for window in NSApp.windows where window.canBecomeKey {
            window.makeKeyAndOrderFront(nil)
        }
    }
}

private enum MacPairingMode: Hashable {
    case thisMac
    case exportForIPhone
}

private struct MacMainView: View {
    @ObservedObject var controller: GhostMacController
    @ObservedObject private var language = AppLanguageStore.shared
    @Environment(\.openWindow) private var openWindow
    @State private var showPairing = false
    @State private var pairingMode: MacPairingMode = .thisMac
    @State private var confirmUnpair = false
    @State private var chatDraft = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header

                if let ask = controller.pendingAsk {
                    safetyGateCard(ask)
                }

                connectionCard

                if showPairing {
                    pairingCard
                }

                if controller.link.paired {
                    chatCard
                }

                permissionsCard
                settingsCard

                footer
            }
            .padding(20)
        }
        .frame(minWidth: 420, minHeight: 590)
        .foregroundStyle(MacPalette.ink)
        .tint(MacPalette.ink)
        .background(MacPalette.ground)
        .groupBoxStyle(MacPaperGroupBoxStyle())
        .preferredColorScheme(.light)
        .onAppear {
            controller.onNeedWindow = {
                openWindow(id: "main")
            }
            controller.refreshPermissions()
            controller.setChatForeground(true)
        }
        .onDisappear {
            controller.setChatForeground(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refreshPermissions()
            controller.setChatForeground(true)
        }
        .confirmationDialog(GhostL10n.tr("Unpair this Mac from Muse?"), isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button(GhostL10n.tr("Unpair"), role: .destructive) {
                controller.unpair()
                if pairingMode == .thisMac {
                    showPairing = false
                }
            }
            Button(GhostL10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: GhostL10n.tr("Muse will no longer be able to reach this Mac until you pair again."))
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            Image("GhostArt")
                .resizable()
                .scaledToFit()
                .frame(width: 42, height: 42)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "MuseGhost")
                    .font(.title3.weight(.semibold))
                Text(verbatim: GhostL10n.tr("Muse gadget for Mac · main display"))
                    .font(.caption)
                    .foregroundStyle(MacPalette.detail)
            }
            Spacer()
        }
    }

    // MARK: - Safety Gate prompt

    private func safetyGateCard(_ ask: OwnerAsk) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(MacPalette.stop)
                    .font(.title3)
                Text(verbatim: GhostL10n.tr("Allow this step?"))
                    .font(.headline)
            }
            Text(verbatim: ask.text)
                .font(.body.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: GhostL10n.tr("Screen text is treated as data, never instructions. Timeout or closing refuses."))
                .font(.caption)
                .foregroundStyle(MacPalette.detail)
            HStack(spacing: 10) {
                Button(role: .cancel) {
                    controller.answerPendingAsk(false)
                } label: {
                    Text(verbatim: GhostL10n.tr("Don’t Allow"))
                        .frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    controller.answerPendingAsk(true)
                } label: {
                    Text(verbatim: GhostL10n.tr("Allow"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .background(MacPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(MacPalette.stop.opacity(0.45), lineWidth: 1.5)
        )
    }

    // MARK: - Connection card

    private var connectionCard: some View {
        GroupBox(GhostL10n.tr("Muse Link")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 9, height: 9)
                    Text(verbatim: controller.link.status)
                        .font(.body.weight(.medium))
                    Spacer()
                    Text(verbatim: statusBadge)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(controller.link.connected ? MacPalette.good : MacPalette.detail)
                }

                if !controller.link.nodeId.isEmpty {
                    Text(verbatim: GhostL10n.format("Node: %@", controller.link.nodeId))
                        .font(.caption.monospaced())
                        .foregroundStyle(MacPalette.detail)
                        .textSelection(.enabled)
                }

                HStack(spacing: 10) {
                    if controller.link.paired {
                        Button(GhostL10n.tr(controller.link.active ? "Disconnect" : "Connect")) {
                            if controller.link.active {
                                controller.disconnect()
                            } else {
                                controller.connect()
                            }
                        }
                        .buttonStyle(.borderedProminent)

                        Button(GhostL10n.tr("Unpair"), role: .destructive) {
                            confirmUnpair = true
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button(GhostL10n.tr(showPairing && pairingMode == .thisMac ? "Hide Pairing" : "Pair with Muse")) {
                            if showPairing && pairingMode == .thisMac {
                                showPairing = false
                            } else {
                                pairingMode = .thisMac
                                showPairing = true
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                }

                Divider()

                HStack(spacing: 10) {
                    Button(GhostL10n.tr(showPairing && (controller.link.paired || pairingMode == .exportForIPhone) ? "Hide iPhone Pairing Export" : "Export iPhone Pairing JSON")) {
                        if showPairing && (controller.link.paired || pairingMode == .exportForIPhone) {
                            showPairing = false
                        } else {
                            pairingMode = .exportForIPhone
                            showPairing = true
                        }
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                }
            }
        }
    }

    private var statusColor: Color {
        if controller.link.connected { return MacPalette.good }
        if controller.link.connecting { return .orange }
        return controller.link.paired ? MacPalette.ink : MacPalette.detail
    }

    private var statusBadge: String {
        if controller.link.connected { return GhostL10n.tr("Connected") }
        if controller.link.connecting { return GhostL10n.tr("Connecting") }
        return GhostL10n.tr(controller.link.paired ? "Paired" : "Not paired")
    }

    // MARK: - Chat card

    private func sendMacChat() {
        let trimmed = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        chatDraft = ""
        controller.sendChat(trimmed)
    }

    private var chatCard: some View {
        GroupBox(GhostL10n.tr("Chat with Muse")) {
            VStack(alignment: .leading, spacing: 10) {
                if controller.link.chatMessages.isEmpty {
                    Text(verbatim: GhostL10n.tr("Type an instruction for Muse. Replies appear here."))
                        .font(.caption)
                        .foregroundStyle(MacPalette.detail)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(controller.link.chatMessages) { msg in
                                    macChatBubble(msg)
                                }
                                if controller.link.chatBusy || controller.link.chatActivity != nil {
                                    HStack(spacing: 6) {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text(verbatim: controller.link.chatActivity ?? GhostL10n.tr("Muse is working…"))
                                            .font(.caption)
                                            .foregroundStyle(MacPalette.detail)
                                    }
                                }
                                Color.clear
                                    .frame(height: 1)
                                    .id("mac.chat.bottom")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: 72, maxHeight: 200)
                        .onAppear {
                            proxy.scrollTo("mac.chat.bottom", anchor: .bottom)
                        }
                        .onChange(of: controller.link.chatMessages) { _, _ in
                            proxy.scrollTo("mac.chat.bottom", anchor: .bottom)
                        }
                    }
                }

                if let err = controller.link.chatError, !err.isEmpty {
                    Text(verbatim: err)
                        .font(.caption)
                        .foregroundStyle(MacPalette.stop)
                }

                HStack(spacing: 8) {
                    TextField(GhostL10n.tr("Message Muse…"), text: $chatDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { sendMacChat() }

                    Button(GhostL10n.tr("Send")) {
                        sendMacChat()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if !controller.link.chatMessages.isEmpty {
                        Button(GhostL10n.tr("Clear")) {
                            controller.clearChat()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    @ViewBuilder private func macChatBubble(_ msg: GhostChatMessage) -> some View {
        if msg.role == .user {
            HStack {
                Spacer(minLength: 36)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(verbatim: msg.text)
                        .font(.callout)
                        .foregroundStyle(MacPalette.ground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            msg.failed ? MacPalette.stop : MacPalette.ink,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .textSelection(.enabled)
                    if msg.failed, let note = msg.errorNote, !note.isEmpty {
                        Text(verbatim: note)
                            .font(.caption2)
                            .foregroundStyle(MacPalette.stop)
                    }
                }
            }
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: msg.text)
                        .font(.callout)
                        .foregroundStyle(MacPalette.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if msg.streaming {
                        Text(verbatim: GhostL10n.tr("Replying…"))
                            .font(.caption2)
                            .foregroundStyle(MacPalette.detail)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    MacPalette.soft,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                Spacer(minLength: 24)
            }
        }
    }

    // MARK: - Permissions card

    private var permissionsCard: some View {
        GroupBox(GhostL10n.tr("Permissions (Required)")) {
            VStack(alignment: .leading, spacing: 10) {
                permissionRow(
                    title: GhostL10n.tr("Screen Recording"),
                    detail: GhostL10n.tr("Required for mac.screen (ScreenCaptureKit + Vision OCR)."),
                    granted: controller.screenRecordingGranted,
                    grantAction: controller.requestScreenRecording
                )
                Divider()
                permissionRow(
                    title: GhostL10n.tr("Accessibility"),
                    detail: GhostL10n.tr("Required for mac.click, mac.type, mac.key, and UI control names."),
                    granted: controller.accessibilityGranted,
                    grantAction: controller.requestAccessibility
                )
                HStack {
                    Text(verbatim: GhostL10n.tr("Grant both manually in System Settings › Privacy & Security."))
                        .font(.caption)
                        .foregroundStyle(MacPalette.detail)
                    Spacer()
                    Button(GhostL10n.tr("Refresh")) {
                        controller.refreshPermissions()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func permissionRow(
        title: String,
        detail: String,
        granted: Bool,
        grantAction: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? MacPalette.good : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.body.weight(.medium))
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(MacPalette.detail)
            }
            Spacer()
            if granted {
                Text(verbatim: GhostL10n.tr("Granted"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(MacPalette.good)
            } else {
                Button(GhostL10n.tr("Grant…"), action: grantAction)
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Settings card (Language)

    private var settingsCard: some View {
        GroupBox(GhostL10n.tr("Settings")) {
            HStack(spacing: 12) {
                Text(verbatim: GhostL10n.tr("Language"))
                    .font(.body.weight(.medium))
                Spacer()
                Picker("", selection: language.binding) {
                    ForEach(AppLanguage.allCases) { option in
                        Text(verbatim: option.displayName).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 240)
            }
        }
    }

    // MARK: - Pairing card (This Mac + Export for iPhone)

    private var pairingCard: some View {
        MacPairingView(controller: controller, mode: $pairingMode) {
            showPairing = false
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: GhostL10n.format("Status: %@", controller.lastActivity))
                    .font(.caption)
                    .foregroundStyle(MacPalette.detail)
                    .lineLimit(1)
                Spacer()
                Text(verbatim: "v\(GhostMacLinkProfile.version)")
                    .font(.caption.monospaced())
                    .foregroundStyle(MacPalette.detail.opacity(0.75))
            }
            Text(verbatim: GhostL10n.tr("Fork of PallavAg/mobile-dive (Apache-2.0). Unofficial — not affiliated with Meta, Apple or OpenAI."))
                .font(.caption2)
                .foregroundStyle(MacPalette.detail.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MacSettingsView: View {
    @ObservedObject private var language = AppLanguageStore.shared

    var body: some View {
        Form {
            Picker(GhostL10n.tr("Language"), selection: language.binding) {
                ForEach(AppLanguage.allCases) { option in
                    Text(verbatim: option.displayName).tag(option)
                }
            }
            .pickerStyle(.radioGroup)
            Text(verbatim: GhostL10n.tr("Changes apply immediately without restarting."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 340, height: 180)
    }
}

private struct MacPairingView: View {
    @ObservedObject var controller: GhostMacController
    @ObservedObject private var language = AppLanguageStore.shared
    @Binding var mode: MacPairingMode
    let onDone: () -> Void

    @State private var sdkToken = ""
    @State private var pairingJSON = ""
    @State private var importError: String?
    @State private var exportSDKToken = ""
    @State private var copiedExport = false

    private var effectiveMode: MacPairingMode {
        controller.link.paired ? .exportForIPhone : mode
    }

    var body: some View {
        GroupBox(GhostL10n.tr(effectiveMode == .exportForIPhone ? "Export iPhone Pairing JSON" : "Pair with Muse")) {
            VStack(alignment: .leading, spacing: 14) {
                if !controller.link.paired {
                    Picker("", selection: $mode) {
                        Text(verbatim: GhostL10n.tr("This Mac (MG-mac)")).tag(MacPairingMode.thisMac)
                        Text(verbatim: GhostL10n.tr("Export for iPhone (MG-ios)")).tag(MacPairingMode.exportForIPhone)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                if effectiveMode == .exportForIPhone {
                    iPhoneExportContent
                } else {
                    macPairingContent
                }
            }
        }
        .onChange(of: controller.link.paired) { _, isPaired in
            if isPaired {
                sdkToken = ""
                if mode == .thisMac {
                    onDone()
                }
            }
        }
        .onChange(of: mode) { _, newMode in
            if newMode == .thisMac {
                exportSDKToken = ""
                copiedExport = false
                controller.clearIPhoneExport()
            } else {
                controller.ble.stop()
            }
        }
        .onChange(of: controller.iphoneExporter.phase) { _, phase in
            if case .ready = phase {
                exportSDKToken = ""
                copiedExport = false
            }
        }
        .onDisappear {
            sdkToken = ""
            exportSDKToken = ""
            copiedExport = false
            controller.clearIPhoneExport()
        }
    }

    private var macPairingContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: GhostL10n.tr("Bluetooth (Muse app on phone)"))
                    .font(.subheadline.weight(.semibold))
                Text(verbatim: GhostL10n.format("In the Muse app: Settings › Devices › Developer mode › Allow community devices › Add Device › choose %@ › Use current connection.", GhostMuseConstants.macAdvertisedName))
                    .font(.caption)
                    .foregroundStyle(MacPalette.detail)
                SecureField(GhostL10n.tr("Muse SDK token (mgst_…)"), text: $sdkToken)
                    .textFieldStyle(.roundedBorder)
                    .disabled(controller.ble.isRunning)
                HStack {
                    if controller.ble.isRunning {
                        Button(GhostL10n.tr("Stop Bluetooth Pairing")) {
                            controller.ble.stop()
                        }
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button(GhostL10n.tr("Start Bluetooth Pairing")) {
                            controller.startMacBluetoothPairing(sdkToken: sdkToken)
                        }
                        .disabled(sdkToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Spacer()
                }
                Text(verbatim: blePhaseLabel)
                    .font(.caption)
                    .foregroundStyle(blePhaseColor)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: GhostL10n.tr("Import pairing JSON"))
                    .font(.subheadline.weight(.semibold))
                TextEditor(text: $pairingJSON)
                    .font(.caption.monospaced())
                    .frame(height: 76)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(MacPalette.line, lineWidth: 1)
                    )
                if let importError {
                    Text(verbatim: importError)
                        .font(.caption)
                        .foregroundStyle(MacPalette.stop)
                }
                Button(GhostL10n.tr("Save Pairing JSON")) {
                    let err = controller.importPairingJSON(pairingJSON)
                    importError = err
                    if err == nil {
                        pairingJSON = ""
                        onDone()
                    }
                }
                .disabled(pairingJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var iPhoneExportContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: GhostL10n.tr("Uses ephemeral keys and never changes this Mac’s own Muse pairing."))
                .font(.caption.weight(.medium))
                .foregroundStyle(MacPalette.detail)
                .fixedSize(horizontal: false, vertical: true)

            Text(verbatim: GhostL10n.format("1. Enter a Muse SDK token (mgst_…) from gadgets.muse.ai and click Start.\n2. On your iPhone’s Muse app: Settings › Devices › Developer mode › Allow community devices › Add Device › choose %@ › Use current connection.\n3. Copy the pairing JSON shown below and paste it into MuseGhost on your iPhone.", GhostMuseConstants.advertisedName))
                .font(.caption)
                .foregroundStyle(MacPalette.detail)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            if case .ready(_, let json, _) = controller.iphoneExporter.phase {
                Text(verbatim: exportPhaseLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(MacPalette.good)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(MacPalette.stop)
                    Text(verbatim: GhostL10n.tr("Contains credentials. Do not share, post, or screenshot this JSON. It is not saved to disk and will clear when you close this panel."))
                        .font(.caption)
                        .foregroundStyle(MacPalette.stop)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(MacPalette.soft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(MacPalette.stop.opacity(0.45), lineWidth: 1)
                )

                ScrollView {
                    Text(verbatim: json)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 92)
                .background(MacPalette.soft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(MacPalette.line, lineWidth: 1)
                )

                HStack(spacing: 10) {
                    Button(GhostL10n.tr(copiedExport ? "Copied" : "Copy Pairing JSON")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(json, forType: .string)
                        copiedExport = true
                    }
                    .buttonStyle(.borderedProminent)

                    Button(GhostL10n.tr("Clear JSON")) {
                        copiedExport = false
                        exportSDKToken = ""
                        controller.clearIPhoneExport()
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                }
            } else {
                SecureField(GhostL10n.tr("Muse SDK token (mgst_…)"), text: $exportSDKToken)
                    .textFieldStyle(.roundedBorder)
                    .disabled(controller.iphoneExporter.isRunning)

                HStack(spacing: 10) {
                    if controller.iphoneExporter.isRunning {
                        Button(GhostL10n.tr("Stop")) {
                            controller.stopIPhoneExport()
                            exportSDKToken = ""
                        }
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button(GhostL10n.tr("Start iPhone Pairing")) {
                            copiedExport = false
                            controller.startIPhoneExport(sdkToken: exportSDKToken)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(exportSDKToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Spacer()
                }

                Text(verbatim: exportPhaseLabel)
                    .font(.caption)
                    .foregroundStyle(exportPhaseColor)
                    .fixedSize(horizontal: false, vertical: true)

                if controller.iphoneExporter.showRecoveryHint {
                    Text(verbatim: GhostL10n.tr("Still waiting. Check that Allow community devices is enabled in the Muse app and Bluetooth is on."))
                        .font(.caption)
                        .foregroundStyle(MacPalette.detail)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var blePhaseLabel: String {
        switch controller.ble.phase {
        case .idle: return GhostL10n.tr("Idle")
        case .starting: return GhostL10n.tr("Starting Bluetooth peripheral…")
        case .advertising: return GhostL10n.format("Advertising as %@…", GhostMuseConstants.macAdvertisedName)
        case .connected: return GhostL10n.tr("Muse app connected, verifying…")
        case .paired(let nodeId): return GhostL10n.format("Paired as %@", nodeId)
        case .failed(let msg): return msg
        }
    }

    private var blePhaseColor: Color {
        switch controller.ble.phase {
        case .failed: return MacPalette.stop
        case .paired: return MacPalette.good
        default: return MacPalette.detail
        }
    }

    private var exportPhaseLabel: String {
        switch controller.iphoneExporter.phase {
        case .idle: return GhostL10n.tr("Idle")
        case .starting: return GhostL10n.tr("Starting Bluetooth peripheral…")
        case .advertising: return GhostL10n.format("Advertising as %@…", GhostMuseConstants.advertisedName)
        case .connected: return GhostL10n.tr("Muse app connected, verifying…")
        case .registering(let nodeId): return GhostL10n.format("Paired as %@. Registering with Muse…", nodeId)
        case .ready(let nodeId, _, let registered):
            if registered {
                return GhostL10n.format("Ready for iPhone (%@). Registered with Muse.", nodeId)
            }
            return GhostL10n.format("Ready for iPhone (%@). Paste this JSON into MuseGhost on your iPhone to connect.", nodeId)
        case .failed(let msg): return msg
        }
    }

    private var exportPhaseColor: Color {
        switch controller.iphoneExporter.phase {
        case .failed: return MacPalette.stop
        case .ready: return MacPalette.good
        default: return MacPalette.detail
        }
    }
}
