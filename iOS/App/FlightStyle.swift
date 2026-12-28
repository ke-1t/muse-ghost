import SwiftUI

/// MuseGhost visual palette: cool ghostly mist surfaces with deep indigo/violet
/// primary accents and high-contrast midnight ink.
enum FlightPalette {
    /// Cool lavender-tinted off-white page ground.
    static let ground = shade(0xF3F1FA)
    /// Crisp white cards and grouped surfaces.
    static let surface = shade(0xFFFFFF)
    /// Quiet violet-tinted secondary button and field fill.
    static let soft = shade(0xE8E4F6)
    /// Hairline dividers and card borders.
    static let line = shade(0xDDD8EE)
    /// High-contrast midnight indigo body ink (16:1+ on ground).
    static let ink = shade(0x181330)
    /// Primary MuseGhost indigo-violet accent (8.2:1 with white text).
    static let accent = shade(0x4B34C7)
    /// Deep twilight indigo for shadows and icon gradients.
    static let accentDeep = shade(0x1A1340)
    /// Muted slate-violet secondary copy (6.7:1+ on ground).
    static let detail = shade(0x585275)
    static let good = shade(0x0F7B58)
    static let stop = shade(0xC92A2A)

    private static func shade(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

struct FlightButton: ButtonStyle {
    enum Tone { case primary, quiet, stop }
    var tone = Tone.primary
    init(_ tone: Tone = .primary) { self.tone = tone }
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).multilineTextAlignment(.center)
            .padding(.horizontal, 20).padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 58)
            .foregroundStyle(tone == .quiet ? FlightPalette.ink : .white)
            .background(
                tone == .quiet ? FlightPalette.soft : tone == .stop ? FlightPalette.stop : FlightPalette.accent,
                in: Capsule()
            )
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduced ? 0.98 : 1)
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.8 : 1)
            .animation(reduced ? nil : .smooth(duration: 0.17), value: configuration.isPressed)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// The smaller choice beside a main button.
struct FlightTextButton: ButtonStyle {
    var color = FlightPalette.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 6).frame(minHeight: 44).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// A round control in the corner of a page or beside a main button.
struct FlightIconButton: ButtonStyle {
    var filled = false
    var size: CGFloat = 44
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: size * 0.41, weight: .medium)).foregroundStyle(FlightPalette.ink)
            .frame(width: size, height: size)
            .background(filled ? FlightPalette.soft : .clear, in: Circle()).contentShape(Circle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// Minimal white sheet ghost mark matching Tools/museghost-icon.svg.
/// Render with `FillStyle(eoFill: true)` so the eyes punch cleanly through.
struct GhostMark: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0.225, y: 0.440))
        p.addCurve(to: CGPoint(x: 0.500, y: 0.160), control1: CGPoint(x: 0.225, y: 0.285), control2: CGPoint(x: 0.348, y: 0.160))
        p.addCurve(to: CGPoint(x: 0.775, y: 0.440), control1: CGPoint(x: 0.652, y: 0.160), control2: CGPoint(x: 0.775, y: 0.285))
        p.addCurve(to: CGPoint(x: 0.785, y: 0.745), control1: CGPoint(x: 0.775, y: 0.560), control2: CGPoint(x: 0.785, y: 0.665))
        p.addCurve(to: CGPoint(x: 0.692, y: 0.842), control1: CGPoint(x: 0.785, y: 0.820), control2: CGPoint(x: 0.742, y: 0.848))
        p.addCurve(to: CGPoint(x: 0.595, y: 0.790), control1: CGPoint(x: 0.652, y: 0.837), control2: CGPoint(x: 0.625, y: 0.790))
        p.addCurve(to: CGPoint(x: 0.500, y: 0.848), control1: CGPoint(x: 0.565, y: 0.790), control2: CGPoint(x: 0.542, y: 0.848))
        p.addCurve(to: CGPoint(x: 0.405, y: 0.790), control1: CGPoint(x: 0.458, y: 0.848), control2: CGPoint(x: 0.435, y: 0.790))
        p.addCurve(to: CGPoint(x: 0.308, y: 0.842), control1: CGPoint(x: 0.375, y: 0.790), control2: CGPoint(x: 0.348, y: 0.837))
        p.addCurve(to: CGPoint(x: 0.215, y: 0.745), control1: CGPoint(x: 0.258, y: 0.848), control2: CGPoint(x: 0.215, y: 0.820))
        p.addCurve(to: CGPoint(x: 0.225, y: 0.440), control1: CGPoint(x: 0.215, y: 0.665), control2: CGPoint(x: 0.225, y: 0.560))
        p.closeSubpath()

        // Left and right eyes (punched out with even-odd fill).
        p.addEllipse(in: CGRect(x: 0.405 - 0.044, y: 0.450 - 0.064, width: 0.088, height: 0.128))
        p.addEllipse(in: CGRect(x: 0.595 - 0.044, y: 0.450 - 0.064, width: 0.088, height: 0.128))

        return p.applying(
            CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width, y: rect.height)
        )
    }
}

/// A slow, slight float for the ghost emblem at rest.
struct FlightBob: ViewModifier {
    let on: Bool
    @State private var driver = VoiceLight()
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        let still = reduced || !on
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { clock in
            let sample = driver.sample(
                time: clock.date.timeIntervalSinceReferenceDate, level: 0, live: false, paused: still, reduced: reduced)
            content.offset(y: reduced ? 0 : 2.5 * sin(sample.elapsed * 2.1))
        }
    }
}

/// MuseGhost hero emblem: deep midnight-indigo/violet aura with the white sheet ghost.
struct FlightCloud: View {
    var symbol: String? = nil
    var level: Double = 0
    var live = false
    var moving = false
    var paused = false
    @State private var driver = VoiceLight()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene

    var body: some View {
        let still = reduced || paused || scene != .active || !(live || moving)
        TimelineView(.animation(minimumInterval: live ? 1 / 30 : 1 / 18, paused: still)) { clock in
            let sample = driver.sample(
                time: clock.date.timeIntervalSinceReferenceDate, level: level,
                live: live, paused: still, reduced: reduced)
            let wave = still ? 0 : sin(sample.elapsed * 2.1)
            let power = reduced && live ? level : sample.amplitude
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                let shape = RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)
                ZStack {
                    shape
                        .fill(aura(wave, power).shadow(.inner(color: .white.opacity(0.22), radius: side * 0.04, y: side * 0.015)))
                        .shadow(color: FlightPalette.accent.opacity(live ? 0.34 : 0.22), radius: side * 0.11, y: side * 0.04)
                    Group {
                        if let symbol {
                            Image(systemName: symbol)
                                .font(.system(size: side * 0.36, weight: .semibold))
                                .foregroundStyle(.white)
                        } else {
                            GhostMark()
                                .fill(.white, style: FillStyle(eoFill: true))
                                .frame(width: side * 0.84, height: side * 0.84)
                        }
                    }
                }
                .frame(width: side, height: side)
                .scaleEffect(reduced ? 1 : 1 + 0.08 * power + 0.012 * wave)
                .offset(y: wave * side * 0.018)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("MuseGhost activity")
        .accessibilityValue("\(Int(level * 100)) percent").accessibilityHidden(!live)
    }

    /// Deep indigo and violet aura that drifts softly when active.
    private func aura(_ wave: Double, _ power: Double) -> MeshGradient {
        let drift = Float(wave * 0.07 + power * 0.1)
        func color(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }
        return MeshGradient(
            width: 3, height: 3,
            points: [[0, 0], [0.5, 0], [1, 0], [0, 0.5], [0.46 + drift, 0.44 - drift], [1, 0.52 + drift], [0, 1], [0.5 - drift, 1], [1, 1]],
            colors: [
                color(0.28, 0.19, 0.65), color(0.20, 0.14, 0.48), color(0.11, 0.08, 0.30),
                color(0.35, 0.24, 0.78), color(0.24, 0.17, 0.58), color(0.12, 0.09, 0.33),
                color(0.16, 0.11, 0.40), color(0.11, 0.08, 0.28), color(0.06, 0.04, 0.16),
            ])
    }
}
