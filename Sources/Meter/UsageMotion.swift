import SwiftUI

struct QuotaRing: View {
    let remaining: Int?
    let tint: Color
    let track: Color
    let lineWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().strokeBorder(track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(remaining ?? 0) / 100)
                .stroke(tint.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .padding(lineWidth / 2)
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: remaining)
        }
        .accessibilityHidden(true)
    }
}

struct QuotaNumber: View {
    let value: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if #available(macOS 14, *) {
                Text(value.map { "\($0)%" } ?? "—")
                    .contentTransition(reduceMotion ? .identity : .numericText())
            } else {
                Text(value.map { "\($0)%" } ?? "—")
            }
        }
        .monospacedDigit()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: value)
    }
}

struct UsagePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

struct RefreshGlyph: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if active && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 1.2) * 300))
            }
        } else {
            Image(systemName: "arrow.clockwise")
        }
    }
}
