import SwiftUI

/// Coordinates are centered on the screen, with 400 units across its short axis.
struct SignalWorld: View {
    let theme: SignalTheme
    let time: Double
    let burst: Double

    var body: some View {
        Canvas(opaque: true, rendersAsynchronously: true) { c, size in
            let scale = min(size.width, size.height) / 400
            guard scale > 0 else { return }
            c.translateBy(x: size.width / 2, y: size.height / 2)
            c.scaleBy(x: scale, y: scale)
            let w = size.width / (2 * scale)
            let h = size.height / (2 * scale)
            let frame = CGRect(x: -w, y: -h, width: w * 2, height: h * 2)
            switch theme {
            case .sunset: sunset(&c, frame)
            case .flower: flower(&c, frame)
            case .jellyfish: jellyfish(&c, frame)
            case .knot: knot(&c, frame)
            case .saucer: saucer(&c, frame)
            case .television: break // Separate layered views handle the CRT.
            }
        }
    }

    func ink(_ rgb: Int) -> Color {
        Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> Path {
        Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
    }

    func gradient(_ colors: [Color], _ top: Double, _ bottom: Double) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: colors), startPoint: point(0, top), endPoint: point(0, bottom))
    }

    func halo(_ c: inout GraphicsContext, _ x: Double, _ y: Double, _ r: Double, _ color: Color) {
        c.fill(oval(x, y, r, r), with: .radialGradient(Gradient(colors: [color, color.opacity(0)]),
                                                       center: point(x, y), startRadius: 0, endRadius: r))
    }

    func stars(_ c: inout GraphicsContext, _ frame: CGRect, drift: Double) {
        var dust = Path()
        for i in 0..<150 {
            let n = Double(i)
            let x = frame.width * ((n * 0.618).truncatingRemainder(dividingBy: 1) - 0.5)
            let y = frame.height * (0.5 - (n * 0.3772 + drift * time).truncatingRemainder(dividingBy: 1))
            let r = 0.8 + 0.55 * sin(n + time * 2)
            dust.addEllipse(in: CGRect(x: x, y: y, width: r * 1.6, height: r * 1.6))
            if i.isMultiple(of: 11) {
                dust.addRect(CGRect(x: x, y: y - r * 3, width: 1, height: r * 7))
                dust.addRect(CGRect(x: x - r * 2, y: y, width: r * 5, height: 1))
            }
        }
        c.fill(dust, with: .color(.white.opacity(0.75)))
    }
}
