//
//  VideoTransitionManager+PreviousTransition.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 5/31/25.
//

import SwiftUI
import AVKit
import OSLog
import Mixpanel
import Combine

// MARK: - Previous Video Transition
extension VideoTransitionManager {
    // Complete transition to the previous video (swiping DOWN)
    func completePreviousVideoTransition(
        geometry: GeometryProxy,
        provider: VideoProvider,
        dragOffset: Binding<CGFloat>,
        isDragging: Binding<Bool>,
        animationDuration: Double
    ) {
        // Check buffer readiness using the buffer state
        let bufferReady = MainActor.assumeIsolated {
            preloadManager.currentPrevBufferState.isReady
        }
        guard bufferReady, let prevPlayer = prevPlayer else {
            let bufferStateDesc = MainActor.assumeIsolated {
                self.preloadManager.currentPrevBufferState.description
            }
            SwipeMetrics.event("refused", ["dir": "prev", "buffer": bufferStateDesc])
            Logger.caching.info("⚠️ TRANSITION: Cannot complete previous transition - buffer not ready (\(bufferStateDesc)) or player nil")
            return
        }
        
        // Track the swipe back event
        Mixpanel.mainInstance().track(event: "Swipe Back")
        
        // Update on main thread
        Task { @MainActor in
            // Mark as transitioning to prevent gesture conflicts
            isTransitioning = true
            
            // Animate transition to completion
            withAnimation(.easeOut(duration: animationDuration)) {
                dragOffset.wrappedValue = geometry.size.height  // Positive for downward movement
            }
        }
        
        // After animation completes, swap previous to current
        DispatchQueue.main.asyncAfter(deadline: .now() + animationDuration) {
            // Stop old player
            provider.player?.pause()
            
            // Update the provider with the previous video's metadata
            provider.currentTitle = self.prevTitle
            provider.currentCollection = self.prevCollection
            provider.currentDescription = self.prevDescription
            provider.currentIdentifier = self.prevIdentifier
            provider.currentFilename = self.prevFilename

            // Also update totalFiles if supported by provider
            if let videoViewModel = provider as? BaseVideoViewModel {
                videoViewModel.totalFiles = self.prevTotalFiles
                Logger.files.info("📊 TRANSITION DOWN: Set provider.totalFiles to \(self.prevTotalFiles) for \(self.prevIdentifier)")
            }
            
            // Unmute the previous player and play it
            prevPlayer.isMuted = false
            
            // Set the previous player as current
            provider.player = prevPlayer
            
            // Play the previous video
            prevPlayer.play()
            
            // Reset animation state
            dragOffset.wrappedValue = 0
            isDragging.wrappedValue = false
            self.isTransitioning = false
            
            // Directly update the TransitionPreloadManager's previous video properties
            Task { @MainActor in
                // Reset the preload manager state
                self.preloadManager.prevVideoReady = false
                self.preloadManager.prevPlayer = nil

                // Post a notification to update UI buffer status immediately
                Logger.caching.info("🔔 POSTING NOTIFICATION: BufferStatusChanged - prevVideoReady is now \(self.preloadManager.prevVideoReady)")
                // Buffer state is now managed by BufferingMonitor directly
            }
            
            // Preload in both directions and advance cache window
            Task {
                await self.handlePostTransitionCaching(provider: provider, direction: .down)
            }
        }
    }
}
