//
//  VideoTrimViewModel+Thumbnails.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import AVFoundation
import UIKit

// MARK: - Timeline
extension VideoTrimViewModel {
    /// Return the fixed visible time window for timeline display
    func calculateVisibleTimeWindow() -> (start: Double, end: Double) {
        timelineManager.calculateVisibleTimeWindow()
    }
    
    /// Convert a time value to a position in the timeline (in pixels)
    func timeToPosition(timeInSeconds: Double, timelineWidth: CGFloat) -> CGFloat {
        timelineManager.timeToPosition(timeInSeconds: timeInSeconds, timelineWidth: timelineWidth)
    }
    
    /// One picture for every 5 seconds, within reason.
    static func thumbnailCount(duration: Double) -> Int {
        duration.isFinite ? Int(min(30, max(10, ceil(duration / 5.0)))) : 10
    }
    
    /// Makes pictures of the part of the video that the timeline shows. They appear one by one.
    func generateThumbnails(from asset: AVAsset) {
        let window = calculateVisibleTimeWindow()
        let count = Self.thumbnailCount(duration: window.end - window.start)
        let step = (window.end - window.start) / Double(count)
        let times = (0..<count).map { CMTime(seconds: window.start + (Double($0) + 0.5) * step, preferredTimescale: 600) }
        thumbnails = Array(repeating: nil, count: count)
        
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 150, height: 150)
        // Any picture from its own part of the timeline will do. That is much faster than the exact one.
        generator.requestedTimeToleranceBefore = CMTime(seconds: step / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: step / 2, preferredTimescale: 600)
        
        thumbnailTask?.cancel()
        thumbnailTask = Task { [weak self] in
            for await result in generator.images(for: times) {
                guard !Task.isCancelled else { return }
                // Damaged places have no picture. The others still do.
                guard let image = try? result.image, let index = times.firstIndex(of: result.requestedTime) else { continue }
                self?.thumbnails[index] = UIImage(cgImage: image)
            }
        }
    }
}
