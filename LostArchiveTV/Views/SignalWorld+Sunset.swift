import SwiftUI

extension SignalWorld {
    func sunset(_ c: inout GraphicsContext, _ frame: CGRect) {
        let night = ink(0x140733)
        let rose = ink(0xff197f)
        c.fill(Path(frame), with: gradient([night, ink(0x55118b), rose, ink(0xff7948)], frame.minY, 36))
        stars(&c, frame, drift: 0)
        let zoom = 1 + burst * burst * 2
        c.scaleBy(x: zoom, y: zoom)
        let r = 96 + 4 * sin(time * 2)
        halo(&c, 0, -52, 211, .orange.opacity(0.7))
        var sun = c
        sun.clip(to: oval(0, -52, r, r))
        let light = gradient([ink(0xfffc86), ink(0xff9937), rose], -150, 28)
        sun.fill(Path(CGRect(x: -101, y: -155, width: 202, height: 76)), with: light)
        for i in 0..<11 {
            let n = Double(i)
            sun.fill(Path(CGRect(x: -101, y: -78 + 11 * n, width: 202, height: 10 - n * 0.72)), with: light)
        }
        for row in 0...1 {
            var mountain = Path()
            mountain.move(to: point(frame.minX - 10, 35))
            for i in -64...64 {
                let x = Double(i) * 12
                let height = min(1, abs(x / 160)) * (48 + 17 * sin(x * 0.1 + Double(row)) + 12 * cos(x * 0.21))
                mountain.addLine(to: point(x, 24 - height + Double(row * 19)))
            }
            mountain.addLine(to: point(frame.maxX + 10, 35))
            c.fill(mountain, with: .color(row == 0 ? ink(0x78218c) : night))
            c.stroke(mountain, with: .color(rose), lineWidth: 1)
        }
        let floorRect = CGRect(x: frame.minX, y: 34, width: frame.width, height: frame.maxY)
        c.fill(Path(floorRect), with: gradient([ink(0x4e086f), night, ink(0x05051d)], 34, 260))
        var grid = Path()
        for i in -36...36 {
            let dx = Double(i) * 0.33
            grid.move(to: point(dx * 16, 34))
            grid.addLine(to: point(dx * (frame.maxY - 18), frame.maxY))
        }
        let scroll = time * 2.3 + burst * 5
        for i in 0..<22 {
            let y = 32 + 2 * pow(1.32, Double(i) + scroll - floor(scroll))
            grid.move(to: point(frame.minX, y))
            grid.addLine(to: point(frame.maxX, y))
        }
        c.stroke(grid, with: .color(.cyan.opacity(0.19)), lineWidth: 5)
        c.stroke(grid, with: gradient([.pink, .cyan, .purple], 34, frame.maxY), lineWidth: 1.35)
        for side in [-1.0, 1.0] {
            var tree = c
            tree.scaleBy(x: side, y: 1)
            tree.translateBy(x: 151, y: side * 15 - 72)
            tree.rotate(by: .degrees(4 * sin(time + side)))
            var trunk = Path()
            trunk.move(to: .zero)
            trunk.addQuadCurve(to: point(47, 174), control: point(4, 96))
            trunk.addLine(to: point(66, 174))
            trunk.addQuadCurve(to: .zero, control: point(19, 97))
            tree.fill(trunk, with: .color(night))
            for i in 0..<9 {
                var leaf = tree
                leaf.rotate(by: .degrees(Double(i) * 36 - 138))
                let length = 56 + 20 * sin(Double(i) * 4)
                var frond = Path()
                frond.move(to: .zero)
                frond.addQuadCurve(to: point(length, 18), control: point(41, -41))
                for j in 1...14 {
                    let f = Double(j) / 14
                    let y = 18 * (1 - f) - 41 * f * (1 - f)
                    frond.addLine(to: point(length * (1 - f), y + (j.isMultiple(of: 2) ? -4 : 4)))
                }
                leaf.fill(frond, with: .color(night))
            }
        }
    }
}
