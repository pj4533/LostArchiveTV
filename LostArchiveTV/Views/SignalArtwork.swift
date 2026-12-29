import SwiftUI

struct SignalArtwork: View {
    let time: Double
    let progress: Double
    let still: Bool
    let theme: SignalTheme

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let side = min(size.width, size.height)
            let unit: CGFloat = min(side * (size.height > size.width * 1.5 ? 0.64 : 0.55), 510)
            let burst = still ? 0 : progress
            let portal = aperture(size: size, unit: unit, burst: burst)
            ZStack {
                if theme == .television {
                    SignalTunnel(time: time, burst: burst)
                    RadialGradient(colors: [Color.black, Color.indigo.opacity(0.32), .clear],
                                   center: .center, startRadius: 0, endRadius: unit * 0.84)
                    television(unit: unit, burst: burst)
                } else {
                    SignalWorld(theme: theme, time: time, burst: burst)
                }
                lettering(size: unit * 0.17)
                    .offset(y: unit * (0.49 + burst * burst))
                    .opacity(max(0, 1 - burst * 4))
            }
            .frame(width: size.width, height: size.height)
            .overlay {
                if burst > 0 {
                    portal.stroke(AngularGradient(colors: [.cyan, .purple, .pink, .orange, .cyan], center: .center),
                                  lineWidth: unit * 0.065 * sin(.pi * burst))
                    portal.stroke(.white, lineWidth: unit * 0.014 * sin(.pi * burst))
                }
            }
            .clipShape(PortalMask(hole: portal), style: FillStyle(eoFill: true))
            .opacity(still ? 1 - progress : min(1, (1 - progress) * 3))
        }
        .clipped()
    }

    private func television(unit: CGFloat, burst: Double) -> some View {
        let pulse = 1 + 0.044 * sin(time * 3.2) + burst * burst * 2.6
        let shiftX = unit * 0.1 * (pulse - 1)
        let shiftY = unit * (-0.12 + 0.028 * sin(time * 2.1))
        return SignalTelevision(time: time)
            .frame(width: unit, height: unit)
            .rotation3DEffect(.degrees(13 * sin(time * 1.5)), axis: (0, 1, 0), perspective: 0.6)
            .rotationEffect(.degrees(5 * cos(time * 1.9)))
            .scaleEffect(pulse)
            .offset(x: shiftX, y: shiftY)
    }

    // Punch through the tube to the live player underneath.
    private struct PortalMask: Shape {
        let hole: Path

        func path(in rect: CGRect) -> Path {
            var shape = Path(rect)
            shape.addPath(hole)
            return shape
        }
    }

    private func aperture(size: CGSize, unit: CGFloat, burst: Double) -> Path {
        guard burst > 0 else { return Path() }
        let radius = hypot(size.width, size.height) * 0.66 * pow(burst, 1.85)
        let x = size.width / 2 - (theme == .television ? unit * 0.1 * (1 - burst) : 0)
        let y = size.height / 2 - unit * (0.0875 - 0.028 * sin(time * 2.1)) * (1 - burst)
        if theme == .flower || theme == .knot {
            return Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }
        return Path(roundedRect: CGRect(x: x - radius, y: y - radius * 0.83,
                                        width: radius * 2, height: radius * 1.66),
                    cornerRadius: radius * 0.62, style: .continuous)
    }

    private func lettering(size: CGFloat) -> some View {
        HStack(spacing: size * 0.015) {
            ForEach(Array("LOADING".enumerated()), id: \.offset) { index, character in
                let wave = sin(time * 4.2 - Double(index) * 0.72)
                Text(String(character))
                    .font(.system(size: size, weight: .black, design: .rounded).italic())
                    .foregroundStyle(.linearGradient(colors: [.white, .white, .cyan], startPoint: .top, endPoint: .bottom))
                    .shadow(color: .purple, radius: 0, x: 0, y: size * 0.055)
                    .shadow(color: .pink, radius: 0, x: 0, y: size * 0.065)
                    .rotationEffect(.degrees(5 * wave))
                    .offset(y: size * 0.095 * wave)
            }
        }
        .fixedSize()
        .shadow(color: .black, radius: size * 0.12, y: size * 0.06)
    }
}
