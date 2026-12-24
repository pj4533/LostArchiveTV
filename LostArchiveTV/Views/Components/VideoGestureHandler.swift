//
//  VideoGestureHandler.swift
//  LostArchiveTV
//
//  Created by Claude on 4/25/25.
//

import SwiftUI
import OSLog

struct VideoGestureHandler: ViewModifier {
    let transitionManager: VideoTransitionManager
    let provider: VideoProvider
    let geometry: GeometryProxy
    
    // Binding values for animation state
    @Binding var dragOffset: CGFloat
    @Binding var isDragging: Bool
    
    // Constants for animation
    let swipeThreshold: CGFloat
    let animationDuration: Double
    
    // Initialize with all dependencies
    init(
        transitionManager: VideoTransitionManager,
        provider: VideoProvider,
        geometry: GeometryProxy,
        dragOffset: Binding<CGFloat>,
        isDragging: Binding<Bool>,
        swipeThreshold: CGFloat = 100,
        animationDuration: Double = 0.15
    ) {
        self.transitionManager = transitionManager
        self.provider = provider
        self.geometry = geometry
        self._dragOffset = dragOffset
        self._isDragging = isDragging
        self.swipeThreshold = swipeThreshold
        self.animationDuration = animationDuration
    }
    
    func body(content: Content) -> some View {
        let dragGesture = DragGesture()
            .onChanged { value in
                guard !transitionManager.isTransitioning else { return }
                
                let translation = value.translation.height
                isDragging = true
                
                // Allow both upward and downward swipes
                if translation < 0 {
                    // Upward swipe (for next video) - only if next video is ready
                    let isNextReady = transitionManager.nextVideoReady
                    Logger.caching.info("🔍 GESTURE CHECK: nextVideoReady=\(isNextReady), isPrevReady=\(transitionManager.prevVideoReady), transitionManager=\(String(describing: ObjectIdentifier(transitionManager)))")

                    if isNextReady {
                        dragOffset = max(translation, -geometry.size.height)
                        Logger.caching.debug("Dragging UP (next): nextVideoReady=true, dragOffset=\(dragOffset)")
                    } else {
                        // Apply small bounce effect for blocked swipes (up to 30px)
                        dragOffset = max(translation, -30)
                        Logger.caching.info("⚠️ BLOCKED Dragging UP: nextVideoReady=false, dragOffset=\(dragOffset), isDragging=\(isDragging), isTransitioning=\(transitionManager.isTransitioning)")
                        Logger.caching.info("⚠️ TRANSITION STATE: nextPlayer=\(transitionManager.nextPlayer != nil ? "exists" : "nil"), prevPlayer=\(transitionManager.prevPlayer != nil ? "exists" : "nil")")
                    }
                } else {
                    // Downward swipe (for previous video) - only if previous video is ready
                    if transitionManager.prevVideoReady {
                        dragOffset = min(translation, geometry.size.height)
                        Logger.caching.debug("Dragging DOWN (prev): prevVideoReady=true, dragOffset=\(dragOffset)")
                    } else {
                        // Apply small bounce effect for blocked swipes (up to 30px)
                        dragOffset = min(translation, 30)
                        Logger.caching.debug("⚠️ BLOCKED Dragging DOWN: prevVideoReady=false")
                    }
                }
            }
            .onEnded { (value: DragGesture.Value) in
                SwipeMetrics.event("swipe", [
                    "dir": value.translation.height < 0 ? "next" : "prev",
                    "feed": "\(type(of: provider))",
                    "transitioning": "\(transitionManager.isTransitioning)",
                    "nextReady": "\(transitionManager.nextVideoReady)",
                    "prevReady": "\(transitionManager.prevVideoReady)"
                ])
                guard !transitionManager.isTransitioning else { return }
                
                let translation = value.translation.height
                let velocity = value.predictedEndTranslation.height - value.translation.height
                
                // If we're not actually dragging significantly, just reset
                if abs(dragOffset) < 10 {
                    withAnimation(.spring(response: animationDuration, dampingFraction: 0.7)) {
                        dragOffset = 0
                        isDragging = false
                    }
                    return
                }
                
                if dragOffset < 0 {
                    // Upward swipe (next video)
                    let shouldComplete = -dragOffset > swipeThreshold || -velocity > 500
                    
                    if shouldComplete && transitionManager.nextVideoReady {
                        // Ends double speed before the player changes
                        (provider as? any VideoControlProvider)?.resetPlaybackRate()
                        
                        // Complete the swipe animation upward (to next video)
                        transitionManager.completeTransition(
                            geometry: geometry,
                            provider: provider,
                            dragOffset: $dragOffset,
                            isDragging: $isDragging,
                            animationDuration: animationDuration,
                            direction: .up
                        )
                    } else {
                        // Enhanced bounce animation for blocked swipes
                        withAnimation(.spring(response: animationDuration, dampingFraction: 0.6, blendDuration: 0.1)) {
                            dragOffset = 0
                            isDragging = false
                        }
                    }
                } else if dragOffset > 0 {
                    // Downward swipe (previous video)
                    let shouldComplete = dragOffset > swipeThreshold || velocity > 500
                    
                    if shouldComplete && transitionManager.prevVideoReady {
                        // Ends double speed before the player changes
                        (provider as? any VideoControlProvider)?.resetPlaybackRate()
                        
                        // Complete the swipe animation downward (to previous video)
                        transitionManager.completeTransition(
                            geometry: geometry,
                            provider: provider,
                            dragOffset: $dragOffset,
                            isDragging: $isDragging,
                            animationDuration: animationDuration,
                            direction: .down
                        )
                    } else {
                        // Enhanced bounce animation for blocked swipes
                        withAnimation(.spring(response: animationDuration, dampingFraction: 0.6, blendDuration: 0.1)) {
                            dragOffset = 0
                            isDragging = false
                        }
                    }
                } else {
                    // Reset animation if no significant drag
                    withAnimation(.spring(response: animationDuration, dampingFraction: 0.6, blendDuration: 0.1)) {
                        dragOffset = 0
                        isDragging = false
                    }
                }
            }
        
        // A simultaneous gesture leaves the player's own controls working
        return content
            .simultaneousGesture(provider.player == nil ? nil : dragGesture)
            .modifier(DoubleSpeedGesture(provider: provider, video: provider.currentIdentifier))
    }
}

extension View {
    func addVideoGestures(
        transitionManager: VideoTransitionManager,
        provider: VideoProvider,
        geometry: GeometryProxy,
        dragOffset: Binding<CGFloat>,
        isDragging: Binding<Bool>,
        swipeThreshold: CGFloat = 100,
        animationDuration: Double = 0.15
    ) -> some View {
        self.modifier(
            VideoGestureHandler(
                transitionManager: transitionManager,
                provider: provider,
                geometry: geometry,
                dragOffset: dragOffset,
                isDragging: isDragging,
                swipeThreshold: swipeThreshold,
                animationDuration: animationDuration
            )
        )
    }
}
