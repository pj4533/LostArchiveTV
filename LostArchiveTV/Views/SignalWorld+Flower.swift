import SwiftUI

extension SignalWorld {
    func flower(_ c: inout GraphicsContext, _ frame: CGRect) {
        let black = ink(0x251043)
        let pink = ink(0xff4498)
        let lemon = ink(0xffeb39)
        let cream = ink(0xfff6d7)
        c.fill(Path(frame), with: .color(pink))
        let radius = hypot(frame.width, frame.height) / 2
        let offset = time * 0.34 + burst * burst * 2.4
        var swirl = Path()
        for i in 0..<14 {
            let a = Double(i) * .pi / 7 + offset
            swirl.move(to: .zero)
            for j in 0...64 {
                let u = Double(j <= 32 ? j : 64 - j) / 32
                let angle = a - u * 2.7 + (j > 32 ? Double.pi / 14 : 0)
                swirl.addLine(to: point(radius * u * cos(angle), radius * u * sin(angle)))
            }
        }
        c.fill(swirl, with: .color(ink(0xff952e)))
        var dots = Path()
        for i in 0..<66 {
            let a = Double(i) * 2.4 - time * 0.16
            let r = 110 + Double(i) / 66 * radius
            let s = 5 + sin(Double(i) + time * 3) * 3
            dots.addPath(oval(r * cos(a), r * sin(a), s, s))
        }
        c.fill(dots, with: .color(cream))
        c.translateBy(x: 0, y: -31)
        let pulse = 1 + 0.053 * sin(time * 3.5) + burst * burst * 3
        c.scaleBy(x: pulse, y: pulse)
        for ring in 0...1 {
            var petals = c
            petals.rotate(by: .radians(time * (ring == 0 ? 0.38 : -0.29)))
            for j in 0..<12 {
                petals.rotate(by: .degrees(30))
                let petal = oval(0, ring == 0 ? -85 : -67, 23, ring == 0 ? 42 : 36)
                petals.fill(petal, with: .color(ring == 0 ? ink(0x20e9b1) : cream))
                petals.stroke(petal, with: .color(black), lineWidth: 3.5)
                if ring == 1 {
                    petals.fill(oval(0, -71, 5, 12 + 3 * cos(time + Double(j))), with: .color(pink))
                }
            }
        }
        c.rotate(by: .degrees(12 * sin(time * 1.9)))
        c.fill(oval(0, 0, 65, 65), with: .color(lemon))
        c.stroke(oval(0, 0, 65, 65), with: .color(black), lineWidth: 5)
        for x in [-21.0, 21.0] {
            c.fill(oval(x, -13, 9, 19), with: .color(black))
            c.fill(oval(x + 3 * cos(time * 3), -19, 4, 6), with: .color(.white))
            c.fill(oval(x * 2, 8, 9, 5), with: .color(pink))
        }
        var grin = Path()
        grin.addArc(center: .zero, radius: 40, startAngle: .degrees(20), endAngle: .degrees(160), clockwise: false)
        c.stroke(grin, with: .color(black), style: StrokeStyle(lineWidth: 6, lineCap: .round))
    }
}
