import Foundation
import AVFoundation
import OSLog

/// Manages exporting trimmed videos and saving to the photo library
class VideoExportService {
    private let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "export")
    private let trimManager = VideoTrimManager()
    
    /// Export and save a trimmed video
    /// - Parameters:
    ///   - localFileURL: The URL of the local video file to trim
    ///   - startTime: Start time for the trim
    ///   - endTime: End time for the trim
    /// - Returns: Boolean indicating success
    /// - Throws: Error if export fails
    func exportAndSaveVideo(
        localFileURL: URL,
        startTime: CMTime,
        endTime: CMTime
    ) async throws -> Bool {
        // Verify the file exists and has content
        if !FileManager.default.fileExists(atPath: localFileURL.path) {
            logger.error("Local file does not exist at path: \(localFileURL.path)")
            throw NSError(domain: "VideoExport", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Video file not found."
            ])
        }
        
        // Get file size for verification
        let attributes = try FileManager.default.attributesOfItem(atPath: localFileURL.path)
        let fileSize = attributes[.size] as? UInt64 ?? 0
        logger.info("Trimming local file: \(localFileURL.path), size: \(fileSize) bytes")
        
        if fileSize == 0 {
            throw NSError(domain: "VideoExport", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Downloaded file is empty. Please try again."
            ])
        }
        
        // Ask before the export, which can take a while
        guard await PhotoLibrary.requestAddAccess() else {
            throw NSError(domain: "VideoExport", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Permission to save to Photos is required. Please allow in Settings."
            ])
        }
        
        try await trimManager.withTrimmedVideo(from: localFileURL, startTime: startTime, endTime: endTime) { clip in
            try await PhotoLibrary.addVideo(at: clip)
        }
        
        logger.info("Video successfully trimmed and saved to Photos")
        return true
    }
}
