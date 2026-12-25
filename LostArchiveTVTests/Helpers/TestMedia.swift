import AVFoundation
import Foundation
import Testing
@testable import LATV

/// A small real video, so player tests need neither the network nor fakes.
enum TestMedia {
    static let duration: Double = 20
    
    private static let shared = Task { try await makeVideo() }
    
    /// A 20 second H.264 video, generated once per test run
    static func video() async throws -> URL {
        try await shared.value
    }
    
    private static func makeVideo() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LATVTests-video.mp4")
        try? FileManager.default.removeItem(at: url)
        
        let side = 64
        let framesPerSecond = 5
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: side,
            AVVideoHeightKey: side
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        let frame = try #require(pixelBuffer)
        for index in 0..<(Int(duration) * framesPerSecond) {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: Int32(framesPerSecond)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: 600))
        await writer.finishWriting()
        
        try #require(writer.status == .completed, "Could not write the test video: \(String(describing: writer.error))")
        return url
    }
}

/// Waits until the condition holds. Returns false if it still does not after the timeout.
@MainActor
func eventually(timeout: Duration = .seconds(20), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

/// Waits until the current video plays and can be paused for good.
///
/// iOS 26 starts a player again for some 35 milliseconds when it is paused right after it started. Nobody is that
/// quick, but a test is.
@MainActor
func playsSteadily(_ queue: PlaybackQueue, sourceLocation: SourceLocation = #_sourceLocation) async {
    await eventually("playing", sourceLocation: sourceLocation) { queue.current?.player?.timeControlStatus == .playing }
    try? await Task.sleep(for: .milliseconds(100))
}
