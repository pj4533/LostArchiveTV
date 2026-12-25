//
//  VideoTrimViewModel+HandleDragging.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import Foundation
import AVFoundation

// MARK: - Handle Dragging
extension VideoTrimViewModel {
    func startLeftHandleDrag(position: CGFloat) {
        pause()
        timelineManager.startLeftHandleDrag(position: position)
        isDraggingLeftHandle = timelineManager.isDraggingLeftHandle
    }
    
    /// The timeline manager reports the new time, and the picture follows the handle.
    func updateLeftHandleDrag(currentPosition: CGFloat, timelineWidth: CGFloat) {
        timelineManager.updateLeftHandleDrag(currentPosition: currentPosition, timelineWidth: timelineWidth)
    }

    func endLeftHandleDrag() {
        timelineManager.endLeftHandleDrag()
        isDraggingLeftHandle = timelineManager.isDraggingLeftHandle
        lastDraggedRightHandle = false
    }

    func startRightHandleDrag(position: CGFloat) {
        pause()
        timelineManager.startRightHandleDrag(position: position)
        isDraggingRightHandle = timelineManager.isDraggingRightHandle
    }

    func updateRightHandleDrag(currentPosition: CGFloat, timelineWidth: CGFloat) {
        timelineManager.updateRightHandleDrag(currentPosition: currentPosition, timelineWidth: timelineWidth)
    }
    
    func endRightHandleDrag() {
        timelineManager.endRightHandleDrag()
        isDraggingRightHandle = timelineManager.isDraggingRightHandle
        lastDraggedRightHandle = true
    }
    
    // For VoiceOver, one second at a time
    
    func moveStart(by seconds: Double) {
        pause()
        timelineManager.moveStart(to: startTrimTime.seconds + seconds)
        lastDraggedRightHandle = false
    }
    
    func moveEnd(by seconds: Double) {
        pause()
        timelineManager.moveEnd(to: endTrimTime.seconds + seconds)
        lastDraggedRightHandle = true
    }
    
    func scrubTimeline(position: CGFloat, timelineWidth: CGFloat) {
        pause()
        timelineManager.scrubTimeline(position: position, timelineWidth: timelineWidth)
        // When user manually scrubs timeline, reset the handle drag tracking
        lastDraggedRightHandle = false
    }
}
