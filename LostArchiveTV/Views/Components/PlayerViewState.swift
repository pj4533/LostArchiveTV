//
//  PlayerViewState.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 5/31/25.
//

import SwiftUI

// Helper class to manage state for the SwipeablePlayerView
class PlayerViewState: ObservableObject {
    @Published var showSavedNotification = false
    @Published var savedIdentifierTitle = ""
    @Published var savedPresetName: String? = nil
    @Published var isDuplicate = false
    
    private var notificationToken: NSObjectProtocol?

    func showSavedConfirmation(title: String, presetName: String? = nil, isDuplicate: Bool = false) {
        self.savedIdentifierTitle = title
        self.savedPresetName = presetName
        self.isDuplicate = isDuplicate
        
        withAnimation {
            self.showSavedNotification = true
        }
    }

    func setupNotificationObserver() {
        // Remove existing observer if it exists
        if let token = notificationToken {
            NotificationCenter.default.removeObserver(token)
            self.notificationToken = nil
        }
        
        // Create a new observer for identifier notifications
        notificationToken = NotificationCenter.default.addObserver(
            forName: .identifierSaved,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self = self else { return }
            
            // Extract information from notification
            if let userInfo = notification.userInfo,
               let title = userInfo["title"] as? String,
               let presetName = userInfo["presetName"] as? String?,
               let isDuplicate = userInfo["isDuplicate"] as? Bool {
                
                // Show the notification
                self.showSavedConfirmation(
                    title: title,
                    presetName: presetName,
                    isDuplicate: isDuplicate
                )
            }
        }
    }
    
    func removeObservers() {
        if let token = notificationToken {
            NotificationCenter.default.removeObserver(token)
            self.notificationToken = nil
        }
    }

    deinit {
        removeObservers()
    }
}

extension Notification.Name {
    /// Sent when a video was saved to a preset. The player on screen shows a message.
    static let identifierSaved = Notification.Name("ShowIdentifierNotification")
}
