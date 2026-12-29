import SwiftUI

/// A twisting tube of light, viewed along its axis. The caller owns the clock
/// so the tunnel, central television and final fly-through stay in phase.
struct SignalTunnel: View {
    let time: Double
    let burst: Double

    private static let spectrum = Gradient(colors: [
        Color(red: 0.06, green: 0.98, blue: 1),
        Color(red: 0.30, green: 0.33, blue: 1),
        Color(red: 0.85, green: 0.13, blue: 1),
        Color(red: 1, green: 0.08, blue: 0.40),
        Color(red: 1, green: 0.65, blue: 0.12),
        Color(red: 0.96, green: 0.22, blue: 0.97),
        Color(red: 0.29, green: 0.23, blue: 1),
        Color(red: 0.06, green: 0.98, blue: 1)
    ])
    private static let midnight = Color(red: 0.022, green: 0.006, blue: 0.079)
    private static let segments = 96
    private static let turns = 21

    var body: some View {
        Canvas(opaque: true, rendersAsynchronously: true) { context, size in
            let short = min(size.width, size.height)
            guard short > 0 else { return }
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let edge = hypot(center.x, center.y)
            let travel = time * 2.1 + 5 * burst * burst
            let near = short * 0.126
            let spread = log(edge * 1.84 / near)
            let frame = CGRect(origin: .zero, size: size)
            context.fill(Path(frame), with: .color(Self.midnight))
            context.translateBy(x: center.x, y: center.y)
            context.blendMode = .plusLighter

            // Equal intervals in log depth keep the near field populated
            // even on a wide phone. The last ring wraps beyond all corners.
            var previous: Path?
            var rails = Path()
            var vertices = [CGPoint]()
            var last = [CGPoint]()
            vertices.reserveCapacity(Self.segments)
            last.reserveCapacity(Self.segments)
            for index in 0..<Self.turns {
                let depth = Double(index) + travel - floor(travel)
                let radius = near * exp(depth * spread / Double(Self.turns - 1))
                let fade = min(1, depth / 4)
                let identity = Double(index) - floor(travel)
                let rotation = time * 0.25 + depth * 0.19
                let ink = GraphicsContext.Shading.conicGradient(
                    Self.spectrum, center: .zero, angle: .radians(rotation + 0.45 * sin(identity))
                )
                vertices.removeAll(keepingCapacity: true)
                crossSection(radius: radius, depth: depth, into: &vertices)
                var rib = Path()
                rib.addLines(vertices)
                rib.closeSubpath()

                // Paint thin sections of wall between ribs. Short, layered
                // strokes give them emissive edges without full-screen blur.
                if let previous {
                    var wall = rib
                    wall.addPath(previous)
                    context.opacity = (0.12 + 0.09 * cos(identity * 2.1)) * fade
                    context.fill(wall, with: ink, style: FillStyle(eoFill: true))
                    for sample in stride(from: 0, to: Self.segments, by: 4) {
                        rails.move(to: last[sample])
                        rails.addLine(to: vertices[sample])
                    }
                }
                let pulse = 0.5 + 0.5 * cos(identity * 2.1 + time)
                let width = max(0.8, radius * 0.006) * (0.65 + pulse)
                context.opacity = fade * 0.12
                context.stroke(rib, with: ink, lineWidth: width * 7)
                context.opacity = fade * 0.34
                context.stroke(rib, with: ink, lineWidth: width * 2.6)
                context.opacity = fade * (0.44 + 0.56 * pulse)
                context.stroke(rib, with: ink, lineWidth: width)
                context.opacity = fade * pulse * 0.57
                context.stroke(rib, with: .color(.white), lineWidth: width * 0.33)
                previous = rib
                swap(&last, &vertices)
            }

            context.opacity = 0.39
            context.stroke(rails, with: .conicGradient(Self.spectrum, center: .zero, angle: .radians(time * 0.5)),
                           lineWidth: min(1.3, short * 0.002))
            sparks(in: &context, edge: edge, origin: near, travel: travel)
        }
        .accessibilityHidden(true)
    }

    private func crossSection(radius: Double, depth: Double, into points: inout [CGPoint]) {
        let bend = depth * 0.35 - time * 0.83
        let dx = 0.098 * sin(bend)
        let dy = 0.10 * cos(bend * 1.1)
        let twist = depth * 0.088 + time * 0.21
        let wave = depth * 0.41 + time * 0.62
        for i in 0..<Self.segments {
            let u = Double(i) * (2 * Double.pi / Double(Self.segments))
            let angle = u + twist
            let petals = 0.14 * sin(5 * angle - wave) + 0.056 * cos(3 * angle + bend)
            let ripples = 0.025 * sin(10 * angle - wave * 2 + time)
            let r = 1 + petals + ripples
            points.append(CGPoint(x: radius * (dx + r * cos(angle)), y: radius * (dy + r * sin(angle))))
        }
    }

    private func sparks(in context: inout GraphicsContext, edge: Double, origin: Double, travel: Double) {
        var streaks = Path()
        var glints = Path()
        for i in 0..<112 {
            let seed = Double(i)
            let z = seed * 0.618034 + travel * 0.055
            let depth = z - floor(z)
            let r = origin + (edge - origin) * depth * depth
            let angle = seed * 2.169 + time * 0.14 + depth * 0.23
            let dx = cos(angle)
            let dy = sin(angle)
            let length = depth * depth * r * (0.05 + burst * 0.35)
            streaks.move(to: CGPoint(x: r * dx, y: r * dy))
            streaks.addLine(to: CGPoint(x: (r + length) * dx, y: (r + length) * dy))
            if i.isMultiple(of: 4) {
                let s = depth * 2.2
                glints.addEllipse(in: CGRect(x: r * dx - s, y: r * dy - s, width: s * 2, height: s * 2))
            }
        }
        context.opacity = 0.72
        context.stroke(streaks, with: .color(.white), style: StrokeStyle(lineWidth: 1 + burst, lineCap: .round))
        context.fill(glints, with: .color(.white))
    }
}
