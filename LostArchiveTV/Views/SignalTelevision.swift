import SwiftUI

/// A little chrome receiver. The parent supplies the clock so all motion stops
/// together when the first picture arrives or Reduce Motion is enabled.
struct SignalTelevision: View {
    let time: Double

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 400
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -200, y: -200)
            drawCase(&context)
            drawTube(&context)
            drawControls(&context)
        }
        .accessibilityHidden(true)
    }

    private let ink = Color(red: 0.055, green: 0.015, blue: 0.16)
    private let plum = Color(red: 0.27, green: 0.036, blue: 0.57)
    private let ice = Color(red: 0.18, green: 1, blue: 0.96)
    private let rose = Color(red: 1, green: 0.08, blue: 0.58)
    private let lilac = Color(red: 0.76, green: 0.56, blue: 1)
    private let violet = Color(red: 0.4, green: 0.18, blue: 0.92)

    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double) -> Path {
        Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius, style: .continuous)
    }

    private func disc(_ x: Double, _ y: Double, _ r: Double) -> Path {
        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    private func metal(_ path: Path, _ colors: [Color], slant: Double = 0) -> GraphicsContext.Shading {
        let rect = path.boundingRect
        return .linearGradient(Gradient(colors: colors),
                               startPoint: CGPoint(x: rect.midX - slant, y: rect.minY),
                               endPoint: CGPoint(x: rect.midX + slant, y: rect.maxY))
    }

    private func drawCase(_ c: inout GraphicsContext) {
        for side in [-1.0, 1.0] {
            let tip = CGPoint(x: 197 + side * 84, y: side < 0 ? 24 : 32)
            var rod = Path()
            rod.move(to: tip)
            rod.addLine(to: CGPoint(x: 197 + side * 8, y: 98))
            c.stroke(rod, with: .color(ink), lineWidth: 11)
            c.stroke(rod, with: metal(rod, [.white, ice, lilac, .white]), lineWidth: 6)
            let ball = disc(tip.x, tip.y, 12)
            c.fill(ball, with: metal(ball, [.white, rose, plum], slant: 6))
            c.stroke(ball, with: .color(.white), lineWidth: 2)
            c.fill(disc(tip.x - 3, tip.y - 4, 3), with: .color(.white))

            let foot = box(157 + side * 109, 311, 86, 54, 16)
            c.fill(foot, with: metal(foot, [ink, plum, ink, violet]))
            c.stroke(foot, with: .color(rose), lineWidth: 3)
        }
        let base = Path(ellipseIn: CGRect(x: 152, y: 76, width: 90, height: 60))
        c.fill(base, with: metal(base, [.white, lilac, violet, ink]))
        c.stroke(base, with: .color(ink), lineWidth: 3)

        // Layered shells model the rounded rear housing and rolled front lip.
        let back = box(17, 99, 370, 248, 58)
        c.fill(back, with: metal(back, [rose, violet, plum, ink, violet, ink], slant: 42))
        c.stroke(back, with: .color(lilac), lineWidth: 3)
        let shell = box(12, 95, 362, 237, 55)
        c.fill(shell, with: metal(shell, [.white, ice, lilac, .white, violet, plum, rose], slant: 74))
        c.stroke(shell, with: .color(.white.opacity(0.85)), lineWidth: 3)
        let panel = box(22, 105, 342, 216, 47)
        c.fill(panel, with: metal(panel, [plum, violet, lilac, violet, plum], slant: 63))
        c.stroke(panel, with: .color(ink), lineWidth: 4)
        let rim = box(29, 113, 263, 201, 53)
        c.fill(rim, with: metal(rim, [ink, plum, ink, ice, .white], slant: 15))
        c.stroke(rim, with: .color(lilac), lineWidth: 2)
    }

    private func drawControls(_ c: inout GraphicsContext) {
        for y in [158.0, 224.0] {
            let dial = disc(327, y, 25)
            c.fill(disc(328, y + 3, 29), with: .color(ink))
            c.fill(dial, with: metal(dial, [.white, ice, violet, plum, lilac], slant: 10))
            c.fill(disc(327, y, 18), with: .color(ink))
            c.stroke(disc(327, y, 19), with: .color(lilac), lineWidth: 2)
            var needle = c
            needle.translateBy(x: 327, y: y)
            needle.rotate(by: .radians(y < 190 ? 0.68 : -0.85))
            needle.fill(box(-4, -16, 8, 29, 4), with: .color(.white))
            needle.fill(box(-3, -15, 6, 10, 3), with: .color(rose))
        }
        for i in 0..<5 {
            let slot = box(305, 265 + 8 * Double(i), 43, 5, 2.5)
            c.stroke(slot, with: .color(lilac), lineWidth: 2)
            c.fill(slot, with: .color(ink))
        }
    }

    private func drawTube(_ context: inout GraphicsContext) {
        var c = context
        c.translateBy(x: 160, y: 213)
        var glass = Path()
        glass.move(to: CGPoint(x: -92, y: -80))
        glass.addCurve(to: CGPoint(x: 92, y: -80), control1: CGPoint(x: -55, y: -91), control2: CGPoint(x: 55, y: -91))
        glass.addCurve(to: CGPoint(x: 92, y: 80), control1: CGPoint(x: 127, y: -71), control2: CGPoint(x: 127, y: 71))
        glass.addCurve(to: CGPoint(x: -92, y: 80), control1: CGPoint(x: 55, y: 91), control2: CGPoint(x: -55, y: 91))
        glass.addCurve(to: CGPoint(x: -92, y: -80), control1: CGPoint(x: -127, y: 71), control2: CGPoint(x: -127, y: -71))
        glass.closeSubpath()
        c.stroke(glass, with: .color(ink), lineWidth: 12)
        c.clip(to: glass)
        c.fill(glass, with: .radialGradient(Gradient(colors: [rose, violet, ink]), center: .zero, startRadius: 28, endRadius: 102))
        for i in 0..<8 {
            let radius = (Double(i) * 14 + time * 21).truncatingRemainder(dividingBy: 112)
            c.stroke(disc(0, 0, radius), with: .color(ice.opacity(0.24)), lineWidth: 2)
        }
        drawEye(c)
        for i in 0..<6 {
            let angle = 0.84 + Double(i % 3) * 0.73 + (i < 3 ? 0 : .pi)
            let pulse = 8 + 3 * sin(time * 3 + angle * 4)
            star(&c, x: 112 * cos(angle), y: 70 * sin(angle), radius: pulse)
        }
        var scan = Path()
        for y in stride(from: -85, to: 86, by: 5) {
            scan.move(to: CGPoint(x: -120, y: y))
            scan.addLine(to: CGPoint(x: 120, y: y))
        }
        c.stroke(scan, with: .color(ink.opacity(0.14)), lineWidth: 1)
        c.fill(box(-101, -76, 142, 13, 7), with: .color(.white.opacity(0.19)))
        c.stroke(glass, with: metal(glass, [.white, ice, violet, rose]), lineWidth: 5)
    }

    private func drawEye(_ context: GraphicsContext) {
        var c = context
        let blink = abs((time + 1).truncatingRemainder(dividingBy: 3.7) - 2.8)
        let height = 7 + 62 * min(blink / 0.16, 1)
        var eye = Path()
        eye.move(to: CGPoint(x: -99, y: 0))
        eye.addCurve(to: CGPoint(x: 99, y: 0), control1: CGPoint(x: -38, y: -height), control2: CGPoint(x: 38, y: -height))
        eye.addCurve(to: CGPoint(x: -99, y: 0), control1: CGPoint(x: 38, y: height), control2: CGPoint(x: -38, y: height))
        eye.closeSubpath()
        c.stroke(eye, with: .color(ink), lineWidth: 15)
        c.fill(eye, with: metal(eye, [ice, .white, .white, lilac]))
        c.clip(to: eye)
        c.translateBy(x: 20 * sin(time * 1.75), y: 5 * sin(time * 2.85))
        c.fill(disc(0, 0, 47), with: .color(ink))
        let rainbow = Gradient(colors: [rose, .orange, .yellow, .mint, ice, .blue, violet, rose])
        c.fill(disc(0, 0, 43), with: .conicGradient(rainbow, center: .zero, angle: .radians(time * 1.8)))
        let pupil = 23 + 3 * sin(time * 3.5)
        c.stroke(disc(0, 0, pupil + 5), with: .color(.white.opacity(0.6)), lineWidth: 2)
        c.fill(disc(0, 0, pupil), with: .color(ink))
        star(&c, x: -12, y: -15, radius: 16)
        c.fill(disc(15, 9, 5), with: .color(.white))
    }

    private func star(_ c: inout GraphicsContext, x: Double, y: Double, radius: Double) {
        var path = Path()
        for i in 0..<8 {
            let a = Double(i) * .pi / 4
            let r = i.isMultiple(of: 2) ? radius : radius * 0.3
            let p = CGPoint(x: x + r * cos(a), y: y + r * sin(a))
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        c.fill(path, with: .color(.white))
    }
}
