import SwiftUI

extension SignalWorld {
    func saucer(_ c: inout GraphicsContext, _ frame: CGRect) {
        let navy = ink(0x110d34)
        let lilac = ink(0xad81ff)
        let lime = ink(0xc1ff53)
        c.fill(Path(frame), with: gradient([navy, ink(0x361471), ink(0xec408b)], frame.minY, frame.maxY))
        stars(&c, frame, drift: 0.019)
        for i in -1...1 {
            var rock = c
            rock.translateBy(x: i == 0 ? frame.maxX * 0.68 : -frame.maxX * 0.72,
                             y: Double(i) * frame.maxY * 0.69 - 12)
            rock.rotate(by: .degrees(23 * sin(time * 0.53 + Double(i))))
            let r = i == -1 ? 28.0 : 14.0
            rock.fill(oval(0, 0, r, r), with: gradient([.yellow, .pink, .purple], -r, r))
            rock.stroke(oval(0, 1, r * 1.7, r * 0.27), with: .color(lilac), lineWidth: 3)
        }
        for i in 0..<2 {
            var skyline = Path()
            for j in -48...48 {
                let x = Double(j) * 14
                let top = frame.maxY - 48 - 31 * sin(x * 0.032) - 8 * cos(x) + Double(i * 29)
                skyline.addRect(CGRect(x: x, y: top, width: 14.5, height: 104))
            }
            c.fill(skyline, with: .color(i == 0 ? ink(0x64116e) : navy))
        }
        let shift = 18 * sin(time * 1.7)
        c.translateBy(x: shift, y: -78 + 7 * cos(time * 3))
        let zoom = 1 + burst * burst * 2
        c.scaleBy(x: zoom, y: zoom)
        var beam = Path()
        beam.move(to: point(-28, 0))
        beam.addLine(to: point(-146 - shift, frame.maxY + 80))
        beam.addLine(to: point(146 - shift, frame.maxY + 80))
        beam.addLine(to: point(28, 0))
        c.fill(beam, with: gradient([lime.opacity(0.79), Color.cyan.opacity(0.01)], 0, frame.maxY + 80))
        for i in 0..<12 {
            let t = (Double(i) / 12 + time * 0.37).truncatingRemainder(dividingBy: 1)
            let y = 196 * (1 - t)
            c.stroke(oval(0, y, 24 + y * 0.32, 6), with: .color(lime.opacity(0.45 * t)), lineWidth: 2.5)
        }
        halo(&c, 0, 0, 111, lime.opacity(0.5))
        let ship = [
            "        XXXXXXX        ",
            "      XXaaaaaaaXX      ",
            "     XawwaaaaaaaaX     ",
            "    XawaaaggaggaaaX    ",
            "    XaaaagggggggaaX    ",
            "    XaaaagXgggXgaaX    ",
            "  XXXXXXgggggggXXXXXX  ",
            " XwwwwwwwwwwwwwwwwwwwX ",
            "XpppppppppppppppppppppX",
            "XggpppggpppggpppggpppgX",
            " XXXpppppppppppppppXXX ",
            "    XXXXXXXXXXXXXXX    "
        ]
        sprite(ship, pixel: 8, in: &c, colors: ["X": navy, "a": .cyan, "p": lilac, "w": .white,
                                                "g": lime])
        c.translateBy(x: -shift * 0.6, y: 105 + 22 * sin(time * 2.3) - burst * 93)
        c.rotate(by: .degrees(16 * cos(time * 2)))
        let cow = [
            "         X  X  ",
            "       XXwXXwXX",
            " X      XwwwwwX",
            "  XXXXXXwXwwXwX",
            " XwwXXwwwwppppX",
            " XwwXXwwwwpXpXX",
            " XwwwwwXXwXXXX ",
            "  XwXXwwXX     ",
            "  XX  XX       "
        ]
        sprite(cow, pixel: 5.4, in: &c, colors: ["X": navy, "w": .white, "p": .pink])
    }

    private func sprite(_ rows: [String], pixel: Double, in c: inout GraphicsContext, colors: [Character: Color]) {
        var paths = [Character: Path]()
        for (y, row) in rows.enumerated() {
            for (x, key) in row.enumerated() where key != " " {
                let left = (Double(x) - Double(row.count) / 2) * pixel
                let top = (Double(y) - Double(rows.count) / 2) * pixel
                paths[key, default: Path()].addRect(CGRect(x: left, y: top, width: pixel, height: pixel))
            }
        }
        for (key, color) in colors {
            if let path = paths[key] { c.fill(path, with: .color(color), style: FillStyle(antialiased: false)) }
        }
    }
}
