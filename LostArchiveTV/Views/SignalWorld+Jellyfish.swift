import SwiftUI

extension SignalWorld {
    func jellyfish(_ c: inout GraphicsContext, _ frame: CGRect) {
        let mint = ink(0x4effe6)
        let coral = ink(0xff72b8)
        c.fill(Path(frame), with: gradient([ink(0x077589), ink(0x07153e), ink(0x160a30)], frame.minY, frame.maxY))
        for i in -5...5 {
            let x = Double(i) * 58 + sin(time * 0.45 + Double(i)) * 22
            var shaft = Path()
            shaft.move(to: point(x, frame.minY))
            shaft.addLine(to: point(x + 27, frame.minY))
            shaft.addLine(to: point(x * 2 - 90, 110))
            c.fill(shaft, with: gradient([mint.opacity(0.19), mint.opacity(0)], frame.minY, 90))
        }
        stars(&c, frame, drift: 0.043)
        c.blendMode = .plusLighter
        for i in 0..<30 {
            let n = Double(i)
            let x = frame.maxX * sin(13.1 * n) + 12 * cos(n + time)
            let y = frame.height * (0.5 - (n * 0.576 + time * 0.066).truncatingRemainder(dividingBy: 1))
            let r = 4 + sin(n) * 3
            c.stroke(oval(x, y, r, r), with: .color(mint.opacity(0.38)), lineWidth: 1)
            c.fill(oval(x - r * 0.4, y - r * 0.4, 1, 1), with: .color(.white))
        }
        for i in -1...1 {
            var bell = c
            let k = Double(i)
            let scale = (i == 0 ? 1.0 : 0.32) * (1 + burst * burst * 3)
            bell.translateBy(x: k * frame.width * 0.39 + 10 * sin(time + k),
                             y: -31 + 16 * cos(time * 2 + k) + k * frame.height * 0.23)
            bell.rotate(by: .degrees(7 * sin(time * 0.85) + k * 18))
            bell.scaleBy(x: scale, y: scale)
            let t = time * 2 + k
            let r = 87 + 11 * cos(t)
            halo(&bell, 0, -35, 158, mint.opacity(0.34))
            for j in -9...9 {
                let n = Double(j)
                let len = 175 + 72 * sin(n * 5 + 1)
                var trail = Path()
                for m in 0...40 {
                    let u = Double(m) / 40
                    let x = n * 7 + (8 + 22 * u) * sin(10 * u - t + n) + u * 24 * cos(t + u * 3)
                    let p = point(x, len * u - 8)
                    if m == 0 { trail.move(to: p) } else { trail.addLine(to: p) }
                }
                let color = j.isMultiple(of: 3) ? coral : mint
                bell.stroke(trail, with: gradient([color, color.opacity(0)], -8, len), lineWidth: j.isMultiple(of: 3) ? 3 : 1)
            }
            let h = 100 - 9 * cos(t)
            var dome = Path()
            dome.move(to: point(-r, 0))
            dome.addCurve(to: point(r, 0), control1: point(-r, -h * 1.36), control2: point(r, -h * 1.36))
            dome.addQuadCurve(to: point(-r, 0), control: point(0, 33))
            bell.fill(dome, with: gradient([mint.opacity(0.82), .blue.opacity(0.27), coral.opacity(0.64)], -h, 12))
            bell.stroke(dome, with: .color(mint), lineWidth: 2.2)
            for j in -6...6 {
                let x = Double(j) * r / 6
                var rib = Path()
                rib.move(to: point(0, -h))
                rib.addQuadCurve(to: point(x, 13 * (1 - x * x / (r * r))), control: point(x, -h))
                bell.stroke(rib, with: .color(.white.opacity(0.34)), lineWidth: 1.3)
            }
            for j in 0..<25 {
                let u = Double(j) * .pi / 24
                bell.fill(oval(r * cos(u), 13 * sin(u) + 3 * sin(8 * u + t), 2.6, 2.6), with: .color(.white))
            }
        }
    }
}
