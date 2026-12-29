import SwiftUI

extension SignalWorld {
    /// Project a trefoil in 3D and paint its cross sections back to front.
    func knot(_ c: inout GraphicsContext, _ frame: CGRect) {
        let gold = ink(0xffb323)
        let blue = ink(0x18ddff)
        c.fill(Path(frame), with: .color(ink(0x080b17)))
        halo(&c, 0, -22, 282, ink(0x173568))
        c.translateBy(x: 0, y: -24)
        let spin = time * 0.6 + burst * 1.4
        for i in 0..<8 {
            var compass = c
            let r = 161 + Double(i) * 37
            compass.rotate(by: .radians(spin * (i.isMultiple(of: 2) ? 1 : -1)))
            compass.stroke(oval(0, 0, r, r), with: .color(i == 0 ? gold : blue.opacity(0.38)),
                           style: StrokeStyle(lineWidth: 1.8, dash: [1, 6, 1, 6, 7, 6]))
            compass.fill(oval(r, 0, 4, 4), with: .color(gold))
            compass.stroke(oval(r, 0, 9, 9), with: .color(gold), lineWidth: 1)
        }
        let pitch = 0.67 * sin(spin)
        let yaw = spin * 1.4
        let zoom = 1 + 2 * burst * burst
        var slices = [(z: Double, center: CGPoint, radius: Double, hue: Double)]()
        for i in 0..<216 {
            let u = Double(i) * .pi / 108
            let a = 34 * (sin(u) + 2 * sin(2 * u))
            let b = 34 * (cos(u) - 2 * cos(2 * u))
            let depth = 42 * sin(3 * u)
            let x = a * cos(yaw) + depth * sin(yaw)
            let z = depth * cos(yaw) - a * sin(yaw)
            let y = b * cos(pitch) - z * sin(pitch)
            let d = b * sin(pitch) + z * cos(pitch)
            let f = zoom * 370 / (370 - d)
            slices.append((d, point(x * f, y * f), 20 * f, 0.5 + 0.5 * sin(3 * u - time * 2)))
        }
        c.rotate(by: .radians(spin * 0.43))
        for s in slices.sorted(by: { $0.z < $1.z }) {
            let x = s.center.x
            let y = s.center.y
            let r = s.radius
            let color = Color(hue: 0.065 + 0.49 * s.hue, saturation: 0.92, brightness: 0.95)
            let finish = Gradient(colors: [.white, color, color.opacity(0.93), ink(0x0d0b34), color])
            c.fill(oval(x, y, r, r), with: .radialGradient(finish, center: point(x - r * 0.32, y - r * 0.4),
                                                           startRadius: 0, endRadius: r * 1.39))
            c.stroke(oval(x, y, r, r), with: .color(.white.opacity(0.53)), lineWidth: 0.7)
        }
    }
}
