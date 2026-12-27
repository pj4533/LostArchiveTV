import UIKit
import SwiftUI

/// The corner radius of the screen, for the glowing edge of the player.
///
/// iOS has no public value for it, so it is estimated from the shape of the device. The edge is blurred, so a few
/// points more or less cannot be seen.
@MainActor
enum ScreenCorners {
    private static var known: CGFloat?
    
    static var radius: CGFloat {
        if let known { return known }
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }
        // Without a window the insets are not known yet, so the estimate is not kept.
        guard let window = windows.first else { return 0 }
        let radius = estimate(insets: window.safeAreaInsets, isPad: window.traitCollection.userInterfaceIdiom == .pad)
        known = radius
        return radius
    }
    
    /// Devices with a home button have square screens and no inset at the bottom. The inset at the notch or the
    /// Dynamic Island, which moves to the sides in landscape, grew together with the corner radius.
    nonisolated static func estimate(insets: UIEdgeInsets, isPad: Bool) -> CGFloat {
        guard insets.bottom > 0 else { return 0 }
        if isPad { return 18 }
        switch max(insets.top, insets.left, insets.right) {
        case 60...: return 62
        case 51...: return 55
        case 45...: return 47
        default: return 40
        }
    }
}

// Path provider to create shapes that match the device's rounded corners
struct DeviceScreenShape {
    static func path(in rect: CGRect, cornerRadius: CGFloat) -> Path {
        let cornerRadius = min(cornerRadius, min(rect.width, rect.height) / 2)
        
        // Use UIBezierPath to create a rounded rect with continuous corners that match iOS style
        let bezierPath = UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius)
        return Path(bezierPath.cgPath)
    }
    
    static func borderPath(in rect: CGRect, cornerRadius: CGFloat, lineWidth: CGFloat) -> Path {
        let outerRect = rect
        let innerRect = rect.insetBy(dx: lineWidth, dy: lineWidth)
        // Too small for a border: the inner rectangle would have no valid place
        guard !innerRect.isEmpty else { return Path() }
        
        var path = Path()
        
        // Outer rounded rectangle
        path.addPath(DeviceScreenShape.path(in: outerRect, cornerRadius: cornerRadius))
        
        // Inner rounded rectangle (subtracted)
        // We need to adjust the inner corner radius to maintain consistent border thickness
        let innerCornerRadius = max(0, cornerRadius - lineWidth)
        let innerPath = DeviceScreenShape.path(in: innerRect, cornerRadius: innerCornerRadius)
        path.addPath(innerPath)
        
        return path
    }
}
