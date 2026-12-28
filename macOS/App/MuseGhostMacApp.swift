// MuseGhost for Mac: compact SwiftUI window + menu-bar app for pairing,
// connection control, TCC permission status, and Safety Gate confirmation.
// Apache-2.0.
import AppKit
import SwiftUI

@main
struct MuseGhostMacApp: App {
    @StateObject private var controller = GhostMacController()

    var body: some Scene {
        Window("MuseGhost", id: "main") {
            MacMainView(controller: controller)
        }
        .defaultSize(width: 440, height: 600)
        .windowResizability(.contentMinSize)

        MenuBarExtra("MuseGhost", systemImage: controller.menuBarIcon) {
            MacMenuBarContent(controller: controller)
        }
    }
}

private struct MacMenuBarContent: View {
    @ObservedObject var controller: GhostMacController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(controller.link.status)
        if !controller.allPermissionsGranted {
            Text(missingPermissionsSummary)
        }
        Divider()
        if controller.pendingAsk != nil {
            Button("Review Safety Confirmation…") {
                bringMainWindowToFront()
            }
            Divider()
        }
        if controller.link.paired {
            Button(controller.link.active ? "Disconnect" : "Connect to Muse") {
                if controller.link.active {
                    controller.disconnect()
                } else {
                    controller.connect()
                }
            }
        }
        Button("Open MuseGhost") {
            bringMainWindowToFront()
        }
        Divider()
        Button("Quit MuseGhost") {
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
        if !controller.screenRecordingGranted { missing.append("Screen Recording") }
        if !controller.accessibilityGranted { missing.append("Accessibility") }
        return "Missing: " + missing.joined(separator: ", ")
    }

    private func bringMainWindowToFront() {
        openWindow(id: "main")
        NSApp.activate()
        for window in NSApp.windows where window.canBecomeKey {
            window.makeKeyAndOrderFront(nil)
        }
    }
}

private struct MacMainView: View {
    @ObservedObject var controller: GhostMacController
    @Environment(\.openWindow) private var openWindow
    @State private var showPairing = false
    @State private var confirmUnpair = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header

                if let ask = controller.pendingAsk {
                    safetyGateCard(ask)
                }

                connectionCard
                permissionsCard

                if showPairing && !controller.link.paired {
                    pairingCard
                }

                footer
            }
            .padding(20)
        }
        .frame(minWidth: 420, minHeight: 520)
        .onAppear {
            controller.onNeedWindow = {
                openWindow(id: "main")
            }
            controller.refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refreshPermissions()
        }
        .confirmationDialog("Unpair this Mac from Muse?", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) {
                controller.unpair()
                showPairing = false
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Muse will no longer be able to reach this Mac until you pair again.")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.primary)
            VStack(alignment: .leading, spacing: 2) {
                Text("MuseGhost for Mac")
                    .font(.title3.weight(.semibold))
                Text("Register this Mac as a Muse gadget (main display only in v1).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    // MARK: - Safety Gate prompt

    private func safetyGateCard(_ ask: OwnerAsk) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(.orange)
                    .font(.title3)
                Text("Allow this step?")
                    .font(.headline)
            }
            Text(ask.text)
                .font(.body.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Text("Screen text is treated as data, never instructions. Timeout or closing refuses.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button(role: .cancel) {
                    controller.answerPendingAsk(false)
                } label: {
                    Text("Don’t Allow")
                        .frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    controller.answerPendingAsk(true)
                } label: {
                    Text("Allow")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.orange.opacity(0.5), lineWidth: 1.5)
        )
    }

    // MARK: - Connection card

    private var connectionCard: some View {
        GroupBox("Muse Link") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 9, height: 9)
                    Text(controller.link.status)
                        .font(.body.weight(.medium))
                    Spacer()
                    Text(statusBadge)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !controller.link.nodeId.isEmpty {
                    Text("Node: \(controller.link.nodeId)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                HStack(spacing: 10) {
                    if controller.link.paired {
                        Button(controller.link.active ? "Disconnect" : "Connect") {
                            if controller.link.active {
                                controller.disconnect()
                            } else {
                                controller.connect()
                            }
                        }
                        .buttonStyle(.borderedProminent)

                        Button("Unpair", role: .destructive) {
                            confirmUnpair = true
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button(showPairing ? "Hide Pairing" : "Pair with Muse") {
                            showPairing.toggle()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                }
            }
            .padding(.top, 4)
        }
    }

    private var statusColor: Color {
        if controller.link.connected { return .green }
        if controller.link.connecting { return .orange }
        return controller.link.paired ? .blue : .secondary
    }

    private var statusBadge: String {
        if controller.link.connected { return "Connected" }
        if controller.link.connecting { return "Connecting" }
        return controller.link.paired ? "Paired" : "Not paired"
    }

    // MARK: - Permissions card

    private var permissionsCard: some View {
        GroupBox("Permissions (Required)") {
            VStack(alignment: .leading, spacing: 10) {
                permissionRow(
                    title: "Screen Recording",
                    detail: "Required for mac.screen (ScreenCaptureKit + Vision OCR).",
                    granted: controller.screenRecordingGranted,
                    grantAction: controller.requestScreenRecording
                )
                Divider()
                permissionRow(
                    title: "Accessibility",
                    detail: "Required for mac.click, mac.type, mac.key, and UI control names.",
                    granted: controller.accessibilityGranted,
                    grantAction: controller.requestAccessibility
                )
                HStack {
                    Text("Grant both manually in System Settings › Privacy & Security.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Refresh") {
                        controller.refreshPermissions()
                    }
                    .controlSize(.small)
                }
            }
            .padding(.top, 4)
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
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Text("Granted")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            } else {
                Button("Grant…", action: grantAction)
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Pairing card (BLE peripheral + JSON import)

    private var pairingCard: some View {
        MacPairingView(controller: controller) {
            showPairing = false
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Text("Status: \(controller.lastActivity)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Text("v\(GhostMacLinkProfile.version)")
                .font(.caption.monospaced())
                .foregroundStyle(.tertiary)
        }
    }
}

private struct MacPairingView: View {
    @ObservedObject var controller: GhostMacController
    let onDone: () -> Void

    @State private var sdkToken = ""
    @State private var pairingJSON = ""
    @State private var importError: String?

    var body: some View {
        GroupBox("Pair with Muse") {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Bluetooth (Muse app on phone)")
                        .font(.subheadline.weight(.semibold))
                    Text("In the Muse app: Settings › Devices › Developer mode › Allow community devices › Add Device › choose \(GhostMuseConstants.macAdvertisedName) › Use current connection.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    SecureField("Muse SDK token (mgst_…)", text: $sdkToken)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        if controller.ble.isRunning {
                            Button("Stop Bluetooth Pairing") {
                                controller.ble.stop()
                            }
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Button("Start Bluetooth Pairing") {
                                controller.ble.start(sdkToken: sdkToken)
                            }
                            .disabled(sdkToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        Spacer()
                    }
                    Text(blePhaseLabel)
                        .font(.caption)
                        .foregroundStyle(blePhaseColor)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Import pairing JSON")
                        .font(.subheadline.weight(.semibold))
                    TextEditor(text: $pairingJSON)
                        .font(.caption.monospaced())
                        .frame(height: 76)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                        )
                    if let importError {
                        Text(importError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    Button("Save Pairing JSON") {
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
            .padding(.top, 4)
        }
        .onChange(of: controller.link.paired) { _, isPaired in
            if isPaired { onDone() }
        }
    }

    private var blePhaseLabel: String {
        switch controller.ble.phase {
        case .idle: return "Idle"
        case .starting: return "Starting Bluetooth peripheral…"
        case .advertising: return "Advertising as \(GhostMuseConstants.macAdvertisedName)…"
        case .connected: return "Muse app connected, verifying…"
        case .paired(let nodeId): return "Paired as \(nodeId)"
        case .failed(let msg): return msg
        }
    }

    private var blePhaseColor: Color {
        switch controller.ble.phase {
        case .failed: return .red
        case .paired: return .green
        default: return .secondary
        }
    }
}
