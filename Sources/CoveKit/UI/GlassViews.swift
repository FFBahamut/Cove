import AppKit
import CoveCore
import SwiftUI

/// Behind-window blur (`NSVisualEffectView`). `state = .active` is essential:
/// the overlay panel never becomes key, and the default `.followsWindowActiveState`
/// would render the inactive (flat grey) material.
public struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    /// Hidden views aren't composited by the window server, so a blur that
    /// comes and goes can stay mounted instead of being rebuilt each time.
    var isVisible = true

    public init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow, isVisible: Bool = true
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.isVisible = isVisible
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = true
        view.appearance = NSAppearance(named: .darkAqua)
        view.isHidden = !isVisible
        return view
    }

    public func updateNSView(_ view: NSVisualEffectView, context: Context) {
        if view.material != material { view.material = material }
        if view.blendingMode != blendingMode { view.blendingMode = blendingMode }
        if view.state != .active { view.state = .active }
        if view.isHidden == isVisible { view.isHidden = !isVisible }
    }
}

/// The pill outline. Attached: square top edge that merges into the bezel,
/// with a small inverse flare at the top corners so the pill grows out of
/// the menu-bar edge. Floating: rounded top corners too (`topRadius`), which
/// makes the resting island a capsule. Both use continuous-curvature corners.
struct NotchPillShape: Shape {
    var topRadius: CGFloat = 0
    var bottomRadius: CGFloat
    var flare: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(topRadius, AnimatablePair(bottomRadius, flare)) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second.first
            flare = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let flare = max(0, min(flare, rect.width / 4))
        let body = CGRect(
            x: rect.minX + flare, y: rect.minY, width: max(rect.width - 2 * flare, 0), height: rect.height)
        let top = max(0, min(topRadius, body.width / 2, body.height / 2))
        let bottom = max(0, min(bottomRadius, body.width / 2, body.height - top))
        // Handle length as a fraction of the radius (0.448 would be circular;
        // shorter handles give the softer, continuous-looking corner).
        let k: CGFloat = 0.38
        var path = Path()
        if top > 0 {
            path.move(to: CGPoint(x: body.minX + top, y: body.minY))
            path.addLine(to: CGPoint(x: body.maxX - top, y: body.minY))
            path.addCurve(
                to: CGPoint(x: body.maxX, y: body.minY + top),
                control1: CGPoint(x: body.maxX - top * k, y: body.minY),
                control2: CGPoint(x: body.maxX, y: body.minY + top * k))
        } else {
            // Top edge spans the flares.
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            // Right flare: concave quarter curve into the body.
            if flare > 0 {
                path.addQuadCurve(
                    to: CGPoint(x: body.maxX, y: rect.minY + flare),
                    control: CGPoint(x: body.maxX, y: rect.minY))
            }
        }
        path.addLine(to: CGPoint(x: body.maxX, y: body.maxY - bottom))
        path.addCurve(
            to: CGPoint(x: body.maxX - bottom, y: body.maxY),
            control1: CGPoint(x: body.maxX, y: body.maxY - bottom * k),
            control2: CGPoint(x: body.maxX - bottom * k, y: body.maxY))
        path.addLine(to: CGPoint(x: body.minX + bottom, y: body.maxY))
        path.addCurve(
            to: CGPoint(x: body.minX, y: body.maxY - bottom),
            control1: CGPoint(x: body.minX + bottom * k, y: body.maxY),
            control2: CGPoint(x: body.minX, y: body.maxY - bottom * k))
        if top > 0 {
            path.addLine(to: CGPoint(x: body.minX, y: body.minY + top))
            path.addCurve(
                to: CGPoint(x: body.minX + top, y: body.minY),
                control1: CGPoint(x: body.minX, y: body.minY + top * k),
                control2: CGPoint(x: body.minX + top * k, y: body.minY))
        } else {
            path.addLine(to: CGPoint(x: body.minX, y: rect.minY + flare))
            if flare > 0 {
                path.addQuadCurve(
                    to: CGPoint(x: rect.minX, y: rect.minY),
                    control: CGPoint(x: body.minX, y: rect.minY))
            }
        }
        path.closeSubpath()
        return path
    }
}

/// The pill's background, drawn from an `IslandSurface` (see CoveCore for
/// the themes). When attached to a hardware notch, `notchMergeStop` keeps
/// the band level with the notch solid black so the pill reads as one piece
/// with the camera housing.
struct PillChrome: View {
    let surface: IslandSurface
    let shape: NotchPillShape
    /// Fraction of the height (0...1) to keep black, or nil.
    let notchMergeStop: CGFloat?
    let shadowOpacity: Double

    /// Where the glows sit: bottom-left, bottom-right, top centre.
    private static var glowCentres: [UnitPoint] {
        [UnitPoint(x: 0.2, y: 1.05), UnitPoint(x: 0.85, y: 1.05), UnitPoint(x: 0.5, y: -0.25)]
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let reach = max(size.height * 1.6, size.width * 0.45, 1)
            let centres = Self.glowCentres
            ZStack {
                // Shadow as its own blurred shape underneath. A `.shadow` on
                // the stack would need a compositing group, which flattens the
                // live NSVisualEffectView below and can freeze the blur.
                if shadowOpacity > 0 {
                    shape.fill(Color.black.opacity(shadowOpacity))
                        .blur(radius: 10)
                        .offset(y: 6)
                }
                // Always mounted (hidden when unused) so switching states or
                // themes never rebuilds an NSVisualEffectView.
                VisualEffectBlur(material: .hudWindow, isVisible: surface.usesBlur)
                    .clipShape(shape)
                shape.fill(
                    LinearGradient(
                        stops: surface.fill.map {
                            Gradient.Stop(color: $0.color.color, location: CGFloat($0.location))
                        },
                        startPoint: .top, endPoint: .bottom))
                ForEach(Array(surface.glows.prefix(centres.count).enumerated()), id: \.offset) { index, glow in
                    shape.fill(
                        RadialGradient(
                            colors: [glow.color, glow.withAlpha(0).color],
                            center: centres[index], startRadius: 0, endRadius: reach))
                }
                if surface.brushed {
                    BrushedStreaks().clipShape(shape)
                }
                if let reflection = surface.reflection {
                    shape.fill(
                        LinearGradient(
                            stops: [
                                .init(color: reflection.color, location: 0),
                                .init(color: reflection.withAlpha(0).color, location: 0.5),
                            ],
                            startPoint: .top, endPoint: .bottom))
                }
                if let stop = notchMergeStop {
                    shape.fill(
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: stop),
                                .init(color: .black.opacity(0), location: min(stop + 0.2, 1)),
                            ],
                            startPoint: .top, endPoint: .bottom))
                }
                shape.stroke(
                    LinearGradient(
                        colors: [surface.rimTop.color, surface.rimBottom.color],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 1)
            }
        }
    }
}

/// Fine horizontal streaks for brushed metal. Drawn once per size change.
struct BrushedStreaks: View {
    var body: some View {
        Canvas { context, size in
            // Fixed pseudo-random sequence: the grain doesn't shimmer when the
            // pill resizes, it just reveals more of the same pattern.
            var seed: UInt32 = 0x9E37_79B9
            var y: CGFloat = 0.5
            while y < size.height {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let shade = Double(seed >> 24) / 255
                let light = shade > 0.5
                let alpha = light ? 0.05 + 0.06 * (shade - 0.5) : 0.04 + 0.08 * shade
                let rect = CGRect(x: 0, y: y, width: size.width, height: 0.5)
                let streak: Color = light ? Color.white.opacity(alpha) : Color.black.opacity(alpha)
                context.fill(Path(rect), with: .color(streak))
                y += 1 + CGFloat(seed >> 30)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Floating glass card (process list, debug label).
public struct GlassCardBackground: View {
    var cornerRadius: CGFloat = 16

    public init(cornerRadius: CGFloat = 16) {
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            VisualEffectBlur(material: .hudWindow)
                .clipShape(shape)
            shape.fill(
                LinearGradient(
                    colors: [Color.black.opacity(0.42), Color.black.opacity(0.58)],
                    startPoint: .top, endPoint: .bottom)
            )
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.28), Color.white.opacity(0.06), Color.white.opacity(0.12)],
                    startPoint: .top, endPoint: .bottom),
                lineWidth: 0.75
            )
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.5), radius: 14, x: 0, y: 8)
    }
}

/// Small glass capsule used for chips/buttons inside the pill.
public struct GlassCapsule: View {
    var highlighted: Bool = false
    var tint: Color = .white

    public init(highlighted: Bool = false, tint: Color = .white) {
        self.highlighted = highlighted
        self.tint = tint
    }

    public var body: some View {
        Capsule(style: .continuous)
            .fill(
                LinearGradient(
                    colors: [tint.opacity(highlighted ? 0.26 : 0.13), tint.opacity(highlighted ? 0.14 : 0.06)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(highlighted ? 0.28 : 0.12), lineWidth: 0.5)
            )
    }
}

/// Glass-style press feedback for plain buttons.
public struct PressableButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.spring(duration: 0.22, bounce: 0.4), value: configuration.isPressed)
    }
}

/// Cosmetic hover highlight for buttons inside the pill. Purely decorative:
/// if the system does not deliver hover to the non-key panel, nothing else
/// depends on it (functional hover - the rings - is hit-tested by the
/// coordinator from its own mouse monitors).
public struct HoverHighlight: ViewModifier {
    // State is stored by hand rather than with @State: in the macOS 27 SDK
    // @State is a macro whose plugin ships only with Xcode, and Cove has to
    // build with just the Command Line Tools.
    var hoveringStorage = State<Bool>(initialValue: false)
    private var hovering: Bool {
        get { hoveringStorage.wrappedValue }
        nonmutating set { hoveringStorage.wrappedValue = newValue }
    }

    public init() {}

    public func body(content: Content) -> some View {
        content
            .background(
                Circle()
                    .fill(Color.white.opacity(hovering ? 0.14 : 0))
                    .frame(width: 30, height: 30)
            )
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.15)) { hovering = inside }
            }
    }
}
