//
//  PlayerButton+Convenience.swift
//  LostArchiveTV
//
//  Created by Claude on 2025-06-30.
//

import SwiftUI

// MARK: - Convenience Initializers

extension PlayerButton {
    /// Creates a standard overlay button with system icon
    static func system(
        _ iconName: String,
        size: ButtonSize = .medium,
        color: ButtonColor = .white,
        action: @escaping () -> Void,
        disabled: Bool = false
    ) -> PlayerButton {
        PlayerButton(
            icon: .system(iconName),
            size: size,
            style: .overlay,
            color: color,
            action: action,
            disabled: disabled
        )
    }
    
    /// Creates a stateful button (like favorite button)
    static func stateful(
        activeIcon: String,
        inactiveIcon: String,
        isActive: Bool,
        activeColor: Color = .red,
        inactiveColor: Color = .white,
        size: ButtonSize = .medium,
        action: @escaping () -> Void,
        disabled: Bool = false,
        hapticFeedback: UIImpactFeedbackGenerator.FeedbackStyle? = .medium
    ) -> PlayerButton {
        PlayerButton(
            icon: .stateful(active: activeIcon, inactive: inactiveIcon, isActive: isActive),
            size: size,
            style: .overlay,
            color: .stateful(active: activeColor, inactive: inactiveColor, isActive: isActive),
            action: action,
            disabled: disabled,
            hapticFeedback: hapticFeedback
        )
    }
}