import SwiftUI
import UIKit

extension FlightFault {
    var localizedTitle: String { GhostL10n.tr(title) }
    var localizedMessage: String { GhostL10n.tr(message) }
    var localizedSteps: [String] { steps.map { GhostL10n.tr($0) } }
}

/// The numbered steps for one failure.
struct FaultSteps: View {
    let fault: FlightFault
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        if !fault.steps.isEmpty { FlightSteps(steps: fault.localizedSteps).accessibilityIdentifier("flight.fault.steps") }
    }
}

/// Opens the report. The code stays visible so it can be read out or searched.
struct FaultDetailsButton: View {
    let fault: FlightFault
    let report: String
    @State private var showing = false
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 6) {
                Text(verbatim: GhostL10n.tr("Details"))
                Text(verbatim: fault.label).foregroundStyle(FlightPalette.detail)
            }
        }
        .buttonStyle(FlightTextButton())
        .accessibilityLabel(GhostL10n.format("Details, code %@", fault.label))
        .accessibilityIdentifier("flight.fault.details")
        .sheet(isPresented: $showing) { FaultSheet(fault: fault, report: report) }
    }
}

struct FaultSheet: View {
    let fault: FlightFault
    let report: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        FlightPage(title: "\(fault.label)", id: "flight.fault.done", close: { dismiss() }) {
            FlightTitle(title: fault.localizedTitle, words: fault.localizedMessage)
            FlightSection {
                Link(destination: fault.link) {
                    FlightRow(title: "Read the guide", icon: "book") { RowArrow(value: "\(fault.label)", leaves: true) }
                }
                .buttonStyle(RowButton()).accessibilityIdentifier("flight.fault.guide")
            }
            FlightSection(title: "Report",
                footer: Brain.chosen == .phone
                    ? "What you said, each step it took, setup steps, times, iPhone model and iOS version. Never pictures or accounts. Nothing is sent unless you share it."
                    : "Setup steps, counts, sound levels, screen sizes, iPhone model and iOS version. Never names, accounts or what was on screen. Nothing is sent unless you share it.") {
                ScrollView(.horizontal) {
                    Text(verbatim: report).font(.caption.monospaced()).lineSpacing(4).textSelection(.enabled).padding(18)
                        .accessibilityIdentifier("flight.fault.report")
                }
                .scrollIndicators(.hidden)
            }
        } bottom: {
            // Always in view, also on a short screen.
            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = report
                    copied = true
                } label: {
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: GhostL10n.tr(copied ? "Copied" : "Copy report"))
                        Text(verbatim: GhostL10n.tr(copied ? "Copied" : "Copy"))
                    }
                    .lineLimit(1)
                }
                .buttonStyle(FlightButton())
                .accessibilityLabel(GhostL10n.tr(copied ? "Copied" : "Copy report")).accessibilityIdentifier("flight.fault.copy")
                ShareLink(item: report) { Text(verbatim: GhostL10n.tr("Share")).lineLimit(1) }
                    .buttonStyle(FlightButton(.quiet)).accessibilityIdentifier("flight.fault.share")
            }
            .frame(maxWidth: 480).padding(.horizontal, 20).padding(.vertical, 10)
        }
        .presentationDetents([.large])
    }
}

@MainActor enum AppSettings {
    static func open() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
    static func notifications() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
    }
}
