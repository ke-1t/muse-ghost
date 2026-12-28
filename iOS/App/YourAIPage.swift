import SwiftUI

/// MuseGhost brain & on-device executor settings.
/// `Brain.ghost` (Muse) is the only active brain; Skydive and OpenRouter remain
/// disabled, and the upstream on-device Local model (Sico-GUI 4B via PhoneMind)
/// is prepared here strictly as an on-device executor under Muse (`phone.task`).
struct YourAIPage: View {
    let brain: Brain
    let use: (Brain) -> Void

    var body: some View {
        ChoicePage(title: "Your AI") {
            FlightSection(
                title: "Brain",
                footer: "Muse operates this iPhone over the Muse Gadget link (Bluetooth pairing + Noise XX).",
                inset: 18
            ) {
                Pick(
                    title: "Muse",
                    note: "Active brain over Muse Gadget link",
                    chosen: true
                ) { use(.ghost) }
                .accessibilityIdentifier("ai.ghost")
            }
            if PhoneMind.shared.present {
                FlightSection(
                    title: "On-device executor (Sico-GUI 4B)",
                    footer: "Optional on-device model used by Muse’s phone.task command for faster multi-step navigation. Not a standalone brain; every risky step still stops for your Allow.",
                    inset: 18
                ) {
                    FlightRow(
                        title: "phone.task executor",
                        note: "Runs locally on the Neural Engine under Muse’s supervision",
                        icon: "cpu"
                    ) { EmptyView() }
                }
                MindSections()
            } else {
                FlightSection(
                    title: "On-device executor (Sico-GUI 4B)",
                    footer: "phone.task requires an iPhone with 8 GB of memory and DiveMind support.",
                    inset: 18
                ) {
                    FlightRow(
                        title: "Not available on this iPhone",
                        note: "Needs 8 GB of memory",
                        icon: "cpu"
                    ) { EmptyView() }
                }
            }
        }
    }
}

enum ModelPrice {
    static func words(_ cents: Double) -> String {
        cents < 1 ? "under 1¢" : cents < 100 ? "\(Int(cents.rounded()))¢" : (cents / 100).formatted(.currency(code: "USD"))
    }
    static func seconds(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(1)))) s" }
}

private struct Pick: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey
    let chosen: Bool
    let action: () -> Void
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title, bundle: language.bundle).font(.body)
                    Text(note, bundle: language.bundle).font(.footnote).foregroundStyle(FlightPalette.detail)
                }
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                if chosen { Image(systemName: "checkmark").font(.body.weight(.semibold)) }
            }
            .padding(.horizontal, 18).padding(.vertical, 13).contentShape(Rectangle())
        }
        .buttonStyle(RowButton()).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
