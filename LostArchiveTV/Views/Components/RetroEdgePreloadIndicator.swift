import SwiftUI
import UIKit
import os

enum PreloadingState: Equatable {
    case preloading
    case preloaded
    
    var color: Color {
        switch self {
        case .preloading:
            return Color.cyan.opacity(0.8)
        case .preloaded:
            return Color.green.opacity(0.8)
        }
    }
    
    var secondaryColor: Color {
        switch self {
        case .preloading:
            return Color.blue.opacity(0.6)
        case .preloaded:
            return Color.green.opacity(0.6)
        }
    }
}

struct RetroEdgePreloadIndicator: View {
    let state: PreloadingState
    
    // Control the transition effect
    @State private var isTransitioning = false
    
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // During a launch the screen can have no size yet
                if geometry.size.width > 0 && geometry.size.height > 0 {
                    // Every part goes at once. The default is to go when its animations are over, and when a part has to go
                    // in the moment in which its endless animation begins, it would be drawn for ever.
                    if state == .preloaded {
                        // Static green border
                        preloadedBorder
                            .transition(.identity)
                    } else {
                        AnimatedBorderView(size: geometry.size)
                            .transition(.identity)
                    }
                    
                    // Add the transition overlay when transitioning
                    if isTransitioning {
                        TransitionOverlay()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .transition(.identity)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .allowsHitTesting(false) // Make sure it doesn't interfere with touch events
            .onChange(of: state) { _, newValue in
                if newValue == .preloaded { startTransition() }
            }
        }
        .ignoresSafeArea()
    }
    
    private var preloadedBorder: some View {
        // Simple static green border - no dots or indicators
        EdgeBorder(width: 2.5)
            .stroke(Color.green.opacity(0.8), lineWidth: 2.5)
            .blur(radius: 2.0)
            .opacity(0.9)
    }
    
    private func startTransition() {
        // Begin the transition
        isTransitioning = true
        
        // End the transition after it completes
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            isTransitioning = false
        }
    }
}

// The overlay that appears during transition
struct TransitionOverlay: View {
    @State private var scale: CGFloat = 0.1
    @State private var opacity: CGFloat = 1.0
    
    // Create a blend from blue to green
    @State private var animationProgress: CGFloat = 0.0
    
    var body: some View {
        ZStack {
            // Outer explosion
            burst(width: 25, color: transitionColor, blur: 40, opacity: opacity, scale: scale)
            
            // Inner explosion
            burst(width: 15, color: transitionSecondaryColor, blur: 30, opacity: opacity * 0.9, scale: scale * 0.9)
        }
        .onAppear {
            scale = 1.0
            animationProgress = 1.0
            opacity = 0
        }
    }
    
    /// Each animation belongs to its own modifier. The page below may be laid out at the same moment, and must not join in.
    private func burst(width: CGFloat, color: Color, blur: CGFloat, opacity: CGFloat, scale: CGFloat) -> some View {
        EdgeBorder(width: width)
            .stroke(color, lineWidth: width)
            .animation(.easeInOut(duration: 0.5), value: animationProgress)
            .blur(radius: blur)
            // Fading out starts slightly delayed
            .animation(.easeIn(duration: 0.4).delay(0.1)) { $0.opacity(opacity) }
            // Full size quickly
            .animation(.easeOut(duration: 0.2)) { $0.scaleEffect(scale) }
    }
    
    // Computed properties for color transition
    private var transitionColor: Color {
        Color.interpolate(
            from: PreloadingState.preloading.color,
            to: PreloadingState.preloaded.color,
            fraction: animationProgress
        )
    }
    
    private var transitionSecondaryColor: Color {
        Color.interpolate(
            from: PreloadingState.preloading.secondaryColor,
            to: PreloadingState.preloaded.secondaryColor,
            fraction: animationProgress
        )
    }
}

/// A pulsing border that runs through the colours of the rainbow. Both animations repeat by themselves, so nothing
/// here runs on a timer.
struct AnimatedBorderView: View {
    let size: CGSize
    
    /// Steps round the colour wheel. A full turn in one step would show nothing, because it ends where it starts.
    private static let hues = Array(stride(from: 0.0, to: 360, by: 30))
    
    /// The device turns. A new border has its new shape at once and the screen has not, so it would lie across the picture.
    /// The green border is the same one all the time and turns with the screen.
    @State private var isTurning = false
    @State private var turn: Task<Void, Never>?
    
    var body: some View {
        // A new border for a new size, so that the size never changes while the endless animation begins. The old one goes
        // at once, see above.
        PulsingBorder()
            .transition(.identity)
            .id([size.width, size.height])
            .geometryGroup()
            .phaseAnimator(Self.hues) { border, hue in
                border.hueRotation(.degrees(hue))
            } animation: { _ in .linear(duration: 13.5 / Double(Self.hues.count)) }
            .animation(isTurning ? nil : PlayerUIState.fade) { $0.opacity(isTurning ? 0 : 1) }
            .onChange(of: size.width > size.height) {
                isTurning = true
                turn?.cancel()
                turn = Task {
                    do { try await Task.sleep(for: PlayerUIState.turnTime) } catch { return }
                    isTurning = false
                }
            }
    }
}

private struct PulsingBorder: View {
    @State private var pulsing = false
    private let color = Color(hue: 0, saturation: 0.7, brightness: 0.9)
    
    var body: some View {
        ZStack {
            // Primary glow - never fades to black
            EdgeBorder(width: pulsing ? 4.5 : 2.0)
                .stroke(color, lineWidth: pulsing ? 4.5 : 2.0)
                .blur(radius: pulsing ? 6.0 : 3.0)
                .opacity(pulsing ? 0.9 : 0.6)
            
            // Secondary inner glow for depth effect
            EdgeBorder(width: pulsing ? 2.5 : 1.5)
                .stroke(color.opacity(0.85), lineWidth: pulsing ? 3.5 : 2.0)
                .blur(radius: pulsing ? 4.0 : 2.0)
                .opacity(pulsing ? 0.8 : 0.5)
        }
        // Not `withAnimation`: that would repeat every change of the whole screen that comes at the same moment
        .animation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true), value: pulsing)
        .onAppear { pulsing = true }
    }
}

// Extension to interpolate between colors
extension Color {
    static func interpolate(from: Color, to: Color, fraction: CGFloat) -> Color {
        // Simple linear interpolation between colors
        let clampedFraction = min(1.0, max(0.0, fraction))
        
        // Convert Colors to UIColors for easier component access
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        
        // Use UIColor conversion for simplicity
        UIColor(from).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        UIColor(to).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        
        // Interpolate each component
        let r = r1 + (r2 - r1) * clampedFraction
        let g = g1 + (g2 - g1) * clampedFraction
        let b = b1 + (b2 - b1) * clampedFraction
        let a = a1 + (a2 - a1) * clampedFraction
        
        return Color(UIColor(red: r, green: g, blue: b, alpha: a))
    }
}

// Custom shape to draw only the edge border
struct EdgeBorder: Shape {
    let width: CGFloat
    let cornerRadius: CGFloat
    
    @MainActor
    init(width: CGFloat) {
        self.width = width
        cornerRadius = ScreenCorners.radius
    }
    
    // Add animation support
    var animatableData: CGFloat {
        get { width }
        set { }  // Read-only, just for animation
    }
    
    #if DEBUG
    /// Tests see here which borders are still drawn. One that was removed but goes on cannot be seen on screen.
    /// SwiftUI also calls this from its own thread.
    static let onDraw = OSAllocatedUnfairLock<(@Sendable (CGSize) -> Void)?>(initialState: nil)
    #endif
    
    func path(in rect: CGRect) -> Path {
        #if DEBUG
        Self.onDraw.withLock { $0 }?(rect.size)
        #endif
        // Use our helper to create a path with the correct device corner radius
        return DeviceScreenShape.borderPath(in: rect, cornerRadius: cornerRadius, lineWidth: width)
    }
}

#Preview {
    @Previewable @State var state = PreloadingState.preloading
    
    ZStack {
        Color.black
        RetroEdgePreloadIndicator(state: state)
        Button(state == .preloading ? "Preloading" : "Preloaded") {
            state = state == .preloading ? .preloaded : .preloading
        }
    }
}
