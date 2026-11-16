import SwiftUI

struct DaylightTheme {
    private static let night: [UInt32] = [0x1B1440, 0x3B2676, 0x120C2A, 0x6D5BC9]
    private static let stops: [(hour: Double, colors: [UInt32])] = [
        (0, night), (5, night),
        (7, [0x9FC4F0, 0xE6D9F3, 0xFFE2B8, 0xFFF4CF]),
        (10, [0xFFD54A, 0xFFE98F, 0xBFE6FF, 0xFFFFFF]),
        (12.5, [0xFFD54A, 0xFFE98F, 0xBFE6FF, 0xFFFFFF]),
        (15, [0xFFB454, 0xFFCF86, 0xFFE4C2, 0xFFF0D0]),
        (17.5, [0xFF7E45, 0xF0557A, 0x7E3F9B, 0xFFD08A]),
        (19.5, night), (24, night)
    ]

    private let colors: [SIMD3<Double>]
    let isDark: Bool

    init(date: Date, calendar: Calendar = .autoupdatingCurrent) {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        let hour = Double(time.hour ?? 0) + Double(time.minute ?? 0) / 60
        let upper = Self.stops.firstIndex { $0.hour > hour } ?? Self.stops.count - 1
        let start = Self.stops[upper - 1]
        let end = Self.stops[upper]
        let fraction = (hour - start.hour) / (end.hour - start.hour)
        let colors = zip(start.colors, end.colors).map { first, second in
            Self.rgb(first) * (1 - fraction) + Self.rgb(second) * fraction
        }
        self.colors = colors
        isDark = colors.prefix(3).map(Self.luminance).reduce(0, +) / 3 < 0.3
    }

    var ink: Color { color(isDark ? 0xF1ECFF : 0x1B2432) }
    var muted: Color { color(isDark ? 0xBDB5D4 : 0x5C6370) }
    var line: Color { isDark ? .white.opacity(0.14) : color(0x141E32).opacity(0.10) }
    var border: Color { .white.opacity(isDark ? 0.19 : 0.66) }
    var control: Color { .white.opacity(isDark ? 0.14 : 0.45) }
    var accent: Color { color(isDark ? 0xDFCAFF : 0x4E2D85) }

    var sky: some View {
        LinearGradient(colors: colors.prefix(3).map(Self.color),
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                RadialGradient(colors: [Self.color(colors[3]).opacity(0.38), .clear],
                               center: .top, startRadius: 0, endRadius: 145)
            }
    }

    var glass: LinearGradient {
        LinearGradient(colors: isDark
                       ? [color(0x3C2E6E).opacity(0.90), color(0x181230).opacity(0.86)]
                       : [.white.opacity(0.89), .white.opacity(0.67)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private func color(_ hex: UInt32) -> Color { Self.color(Self.rgb(hex)) }

    private static func color(_ rgb: SIMD3<Double>) -> Color {
        Color(red: rgb.x, green: rgb.y, blue: rgb.z)
    }

    private static func rgb(_ hex: UInt32) -> SIMD3<Double> {
        SIMD3(Double((hex >> 16) & 255), Double((hex >> 8) & 255), Double(hex & 255)) / 255
    }

    private static func luminance(_ rgb: SIMD3<Double>) -> Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.x) + 0.7152 * linear(rgb.y) + 0.0722 * linear(rgb.z)
    }
}
