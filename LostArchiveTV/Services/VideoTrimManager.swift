import Foundation
import AVFoundation
import OSLog

class VideoTrimManager {
    private let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "trimming")
    
    /// Exports part of a video and hands the file to `use`. The file is deleted afterwards, whatever happens.
    func withTrimmedVideo(
        from url: URL,
        startTime: CMTime,
        endTime: CMTime,
        use: (URL) async throws -> Void
    ) async throws {
        self.logger.info("Starting trim process with URL: \(url.absoluteString)")
        
        // Validate the source file exists
        guard FileManager.default.fileExists(atPath: url.path) else {
            self.logger.error("Source file does not exist: \(url.path)")
            throw NSError(domain: "VideoTrimManager", code: 1, userInfo: [NSLocalizedDescriptionKey: "Source video file not found"])
        }
        
        let outputURL = TrimmedVideoFile.makeURL()
        defer { try? FileManager.default.removeItem(at: outputURL) }
        
        try await performTrim(asset: AVURLAsset(url: url), startTime: startTime, endTime: endTime, outputURL: outputURL)
        try await use(outputURL)
    }
    
    // Modern async/await implementation of video trimming
    private func performTrim(asset: AVAsset, startTime: CMTime, endTime: CMTime, outputURL: URL) async throws {
        // Validate the asset properties
        do {
            // Load duration
            let duration = try await asset.load(.duration)
            let durationSeconds = CMTimeGetSeconds(duration)
            
            self.logger.info("Asset loaded successfully. Duration: \(durationSeconds) seconds")
            
            // Rounding can put the end just behind the end of the file
            let endTime = min(endTime, duration)
            
            // Validate time range
            if startTime >= duration {
                let error = NSError(domain: "VideoTrimManager", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Invalid time range for trimming"
                ])
                throw error
            }
            
            // Calculate trim range duration
            let rangeDuration = CMTimeSubtract(endTime, startTime)
            if CMTimeGetSeconds(rangeDuration) <= 0 {
                throw NSError(domain: "VideoTrimManager", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "Invalid trim duration (must be positive)"
                ])
            }
            
            // Create export session
            guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
                throw NSError(domain: "VideoTrimManager", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "Failed to create export session"
                ])
            }
            
            exportSession.timeRange = CMTimeRange(start: startTime, duration: rangeDuration)
            
            // Log detailed export information
            self.logger.info("Starting export: start=\(startTime.seconds)s, end=\(endTime.seconds)s, duration=\(rangeDuration.seconds)s")
            
            // Export and wait for completion. Failure and cancellation throw.
            try await exportSession.export(to: outputURL, as: .mp4)
            
            guard FileManager.default.fileExists(atPath: outputURL.path) else {
                throw NSError(domain: "VideoTrimManager", code: 5, userInfo: [
                    NSLocalizedDescriptionKey: "Export completed but file not found"
                ])
            }
            // Get file size for logging
            let attributes = try FileManager.default.attributesOfItem(atPath: outputURL.path)
            let fileSize = attributes[.size] as? UInt64 ?? 0
            self.logger.info("Export completed successfully. File size: \(fileSize) bytes")
        } catch {
            self.logger.error("Trim operation failed: \(error.localizedDescription)")
            throw error
        }
    }
}
