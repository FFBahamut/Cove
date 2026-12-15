import CoveCore
import CoveKit
import CoveModMonitorCore
import SwiftUI

/// Reports ring frames (panel-local) to the mod's hover hit-testing.
struct GaugeFramesKey: PreferenceKey {
    static let defaultValue: [TelemetryGauge: CGRect] = [:]
    static func reduce(value: inout [TelemetryGauge: CGRect], nextValue: () -> [TelemetryGauge: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Circular progress ring (CPU / RAM) with an angular gradient, glowing end
/// cap and a spring-animated value. Reports its panel-local frame so the
/// coordinator can hit-test hover (-> process list). Highlighted while its
/// process list is shown.
struct RingGaugeView: View {
    let gauge: TelemetryGauge
    let title: String
    let percent: Double
    let colors: [Color]
    let isHighlighted: Bool

    static let diameter: CGFloat = 46
    static let lineWidth: CGFloat = 5
    /// Room around the ring for the hover highlight.
    static let padding: CGFloat = 4
    /// Width the gauge takes in a row.
    static var outerWidth: CGFloat { diameter + 2 * padding }

    var body: some View {
        let safePercent = percent.isFinite ? percent : 0
        let fraction = min(max(safePercent / 100, 0), 1)
        VStack(spacing: 4) {
            ZStack {
                // Track.
                Circle()
                    .stroke(Color.white.opacity(0.10), lineWidth: Self.lineWidth)
                // Glow.
                RingArc(fraction: fraction)
                    .stroke(colors.last ?? .white, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
                    .blur(radius: 4)
                    .opacity(isHighlighted ? 0.85 : 0.45)
                // Value.
                RingArc(fraction: fraction)
                    .stroke(
                        AngularGradient(
                            colors: colors + [colors.first ?? .white],
                            center: .center,
                            startAngle: .degrees(-90),
                            endAngle: .degrees(270)),
                        style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round)
                    )
                Text("\(Int(safePercent.rounded()))%")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .contentTransition(.numericText(value: safePercent))
            }
            .frame(width: Self.diameter, height: Self.diameter)
            .animation(NotchStyle.gauge, value: fraction)
            .animation(NotchStyle.gauge, value: Int(safePercent.rounded()))

            HStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                Image(systemName: "chevron.down")
                    .font(.system(size: 6, weight: .heavy))
                    .opacity(isHighlighted ? 1 : 0.5)
                    .rotationEffect(.degrees(isHighlighted ? 180 : 0))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.white.opacity(isHighlighted ? 0.95 : 0.55))
        }
        .padding(Self.padding)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(isHighlighted ? 0.10 : 0))
        )
        .scaleEffect(isHighlighted ? 1.06 : 1)
        .animation(.spring(duration: 0.3, bounce: 0.35), value: isHighlighted)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: GaugeFramesKey.self,
                    value: [gauge: proxy.frame(in: .named(NotchStyle.panelSpace))])
            }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(Int(safePercent.rounded())) percent")
        .accessibilityHint("Hover to list the processes using the most \(gauge == .cpu ? "CPU" : "memory")")
    }
}

/// Arc from 12 o'clock clockwise; animatable fraction (so springs interpolate
/// the arc itself, not just a trim snapshot).
struct RingArc: Shape {
    var fraction: Double

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let clamped = min(max(fraction.isFinite ? fraction : 0, 0.0015), 1)
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        path.addArc(
            center: CGPoint(x: rect.midX, y: rect.midY),
            radius: radius,
            startAngle: .degrees(-90),
            endAngle: .degrees(-90 + 360 * clamped),
            clockwise: false)
        return path
    }
}
