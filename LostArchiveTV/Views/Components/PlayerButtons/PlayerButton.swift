import SwiftUI

/// A unified button component that supports all player button styles and configurations
struct PlayerButton: View {
    // MARK: - Properties
    
    let icon: ButtonIcon
    let size: ButtonSize
    let style: ButtonStyle
    let color: ButtonColor
    let action: () -> Void
    let disabled: Bool
    let showShadow: Bool
    let hapticFeedback: UIImpactFeedbackGenerator.FeedbackStyle?
    let touchTargetSize: CGFloat
    
    // MARK: - Initialization
    
    init(
        icon: ButtonIcon,
        size: ButtonSize = .medium,
        style: ButtonStyle = .overlay,
        color: ButtonColor = .white,
        action: @escaping () -> Void,
        disabled: Bool = false,
        showShadow: Bool = true,
        hapticFeedback: UIImpactFeedbackGenerator.FeedbackStyle? = nil,
        touchTargetSize: CGFloat = 44
    ) {
        self.icon = icon
        self.size = size
        self.style = style
        self.color = color
        self.action = action
        self.disabled = disabled
        self.showShadow = showShadow
        self.hapticFeedback = hapticFeedback
        self.touchTargetSize = touchTargetSize
    }
    
    // MARK: - Body
    
    var body: some View {
        switch style {
        case .overlay: overlayButton
        case .minimal: minimalButton
        }
    }
}

// MARK: - Preview

#Preview {
    VStack(spacing: 20) {
        HStack(spacing: 20) {
            // Standard overlay buttons
            PlayerButton.system("heart", action: {})
            PlayerButton.system("gearshape.fill", action: {})
            PlayerButton.system("backward.end", size: .small, action: {})
        }
        
        HStack(spacing: 20) {
            // Stateful button (favorite)
            PlayerButton.stateful(
                activeIcon: "heart.fill",
                inactiveIcon: "heart",
                isActive: true,
                action: {}
            )
            
            PlayerButton.stateful(
                activeIcon: "heart.fill",
                inactiveIcon: "heart",
                isActive: false,
                action: {}
            )
        }
    }
    .padding()
    .background(Color.blue) // To see buttons against background
}