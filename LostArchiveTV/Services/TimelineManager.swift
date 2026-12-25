//
//  TimelineManager.swift
//  LostArchiveTV
//
//  Created by Claude on 4/25/25.
//

import Foundation
import AVFoundation
import OSLog

class TimelineManager {
    // Trim bounds
    private(set) var startTrimTime: CMTime
    private(set) var endTrimTime: CMTime
    private(set) var currentTime: CMTime
    private(set) var assetDuration: CMTime
    
    // Dragging state
    private(set) var isDraggingLeftHandle = false
    private(set) var isDraggingRightHandle = false
    
    // Fixed visible window (calculated once at initialization)
    private let initialVisibleWindow: (start: Double, end: Double)
    
    // Minimum distance between handles in seconds
    private let minimumTrimDuration: Double = 1.0
    
    // Callbacks for updating the view model
    var onUpdateStartTime: ((CMTime) -> Void)?
    var onUpdateEndTime: ((CMTime) -> Void)?
    var onSeekToTime: ((CMTime, Bool) -> Void)?
    
    init(startTrimTime: CMTime, endTrimTime: CMTime, currentTime: CMTime, assetDuration: CMTime) {
        self.startTrimTime = startTrimTime
        self.endTrimTime = endTrimTime
        self.currentTime = currentTime
        self.assetDuration = assetDuration
        
        // Calculate the initial visible window once during initialization
        let selectionDuration = endTrimTime.seconds - startTrimTime.seconds
        // A short selection needs more room, so that it can still be made longer
        let paddingAmount = selectionDuration < 30 ? 15 : selectionDuration * 0.2
        let visibleStart = max(0, startTrimTime.seconds - paddingAmount)
        let visibleEnd = min(assetDuration.seconds, endTrimTime.seconds + paddingAmount)
        self.initialVisibleWindow = (visibleStart, visibleEnd)
    }
    
    // Update current time without affecting trim bounds
    func updateCurrentTime(_ time: CMTime) {
        self.currentTime = time
    }
    
    // Return the fixed visible time window for timeline display
    func calculateVisibleTimeWindow() -> (start: Double, end: Double) {
        // Always return the same fixed window that was calculated during initialization
        return initialVisibleWindow
    }
    
    // Convert a time value to a position in the timeline
    func timeToPosition(timeInSeconds: Double, timelineWidth: CGFloat) -> CGFloat {
        // Get the current visible window
        let visibleWindow = calculateVisibleTimeWindow()
        let visibleStart = visibleWindow.start
        let visibleEnd = visibleWindow.end
        let visibleDuration = visibleEnd - visibleStart

        // Protect against division by zero
        guard visibleDuration > 0 else { return 0 }

        // Calculate normalized position (can be outside 0 to 1) within visible window
        let normalizedPosition = (timeInSeconds - visibleStart) / visibleDuration

        // Don't clamp positions for handle dragging - this allows handles to move into margins
        // Note: We still apply constraints on the actual time values in updateLeftHandleDrag/updateRightHandleDrag

        // Convert to UI position (can be outside the timeline width)
        return CGFloat(normalizedPosition) * timelineWidth
    }
    
    // Convert a position in the timeline to a time value
    func positionToTime(position: CGFloat, timelineWidth: CGFloat) -> Double {
        // Get the current visible window
        let visibleWindow = calculateVisibleTimeWindow()
        let visibleStart = visibleWindow.start
        let visibleEnd = visibleWindow.end
        let visibleDuration = visibleEnd - visibleStart

        // Protect against division by zero
        guard timelineWidth > 0 else { return visibleStart }

        // Calculate normalized position (can be outside 0 to 1)
        let normalizedPosition = Double(position) / Double(timelineWidth)

        // Don't clamp the normalized position - this allows handles to be dragged into margins
        // The actual time constraints are applied in updateLeftHandleDrag/updateRightHandleDrag

        // Convert to time value (can be outside visible window)
        let time = visibleStart + (normalizedPosition * visibleDuration)

        // We don't clamp the result here to allow moving into margins
        // Time constraints will be applied in the drag update methods
        return time
    }
    
    // MARK: - Left Handle Dragging
    
    func startLeftHandleDrag(position: CGFloat) {
        isDraggingLeftHandle = true
    }
    
    func updateLeftHandleDrag(currentPosition: CGFloat, timelineWidth: CGFloat) {
        guard isDraggingLeftHandle else { return }
        
        // Convert position to time
        let newStartTimeSeconds = positionToTime(position: currentPosition, timelineWidth: timelineWidth)
        
        moveStart(to: newStartTimeSeconds)
    }
    
    /// Moves the start as far as the end and the video allow.
    func moveStart(to newStartTimeSeconds: Double) {
        // Constrain within valid range (0 to endTrimTime - minimumTrimDuration)
        let maxStartTime = endTrimTime.seconds - minimumTrimDuration
        let constrainedStartTime = max(0, min(newStartTimeSeconds, maxStartTime))
        
        // Create CMTime from constrained seconds
        let newStartTime = CMTime(seconds: constrainedStartTime, preferredTimescale: 600)
        
        // Update start trim time
        startTrimTime = newStartTime
        
        // Notify view model
        onUpdateStartTime?(newStartTime)
        
        // Also update current time to match the handle, indicating this is from a handle drag
        onSeekToTime?(newStartTime, true)
    }
    
    func endLeftHandleDrag() {
        // Stop dragging state
        isDraggingLeftHandle = false
    }
    
    // MARK: - Right Handle Dragging
    
    func startRightHandleDrag(position: CGFloat) {
        isDraggingRightHandle = true
    }
    
    func updateRightHandleDrag(currentPosition: CGFloat, timelineWidth: CGFloat) {
        guard isDraggingRightHandle else { return }
        
        // Convert position to time
        let newEndTimeSeconds = positionToTime(position: currentPosition, timelineWidth: timelineWidth)
        
        moveEnd(to: newEndTimeSeconds)
    }
    
    /// Moves the end as far as the start and the video allow.
    func moveEnd(to newEndTimeSeconds: Double) {
        // Constrain within valid range (startTrimTime + minimumTrimDuration to assetDuration)
        let minEndTime = startTrimTime.seconds + minimumTrimDuration
        let constrainedEndTime = min(assetDuration.seconds, max(newEndTimeSeconds, minEndTime))
        
        // Create CMTime from constrained seconds
        let newEndTime = CMTime(seconds: constrainedEndTime, preferredTimescale: 600)
        
        // Update end trim time
        endTrimTime = newEndTime
        
        // Notify view model
        onUpdateEndTime?(newEndTime)
        
        // Also update current time to match the handle, indicating this is from a handle drag
        onSeekToTime?(newEndTime, true)
    }
    
    func endRightHandleDrag() {
        // Stop dragging state
        isDraggingRightHandle = false
    }
    
    // MARK: - Timeline Scrubbing
    
    func scrubTimeline(position: CGFloat, timelineWidth: CGFloat) {
        // Convert position to time
        let timeSeconds = positionToTime(position: position, timelineWidth: timelineWidth)
        
        // Constrain to trim bounds
        let constrainedTime = max(startTrimTime.seconds, min(endTrimTime.seconds, timeSeconds))
        
        // Create CMTime from constrained seconds
        let newTime = CMTime(seconds: constrainedTime, preferredTimescale: 600)
        
        // Update current time
        currentTime = newTime
        
        // Notify view model for seeking (true = from handle drag/scrub)
        onSeekToTime?(newTime, true)
    }
}