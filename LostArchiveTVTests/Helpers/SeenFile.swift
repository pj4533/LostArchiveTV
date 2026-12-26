//
//  SeenFile.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing

/// What Apple's decoders see and hear in an ordinary file, with the times that a player shows.
struct SeenFile: Sendable {
    /// A picture as 32 by 24 levels of grey.
    typealias Look = [Int]

    private(set) var pictures: [(time: Double, look: Look)] = []
    /// When tones begin.
    private(set) var tones: [Double] = []
    private(set) var soundSeconds = 0.0
    /// Loudest moment, 1 is the most.
    private(set) var peak = 0.0
    let seconds: Double

    init(_ url: URL) async throws {
        let asset = AVURLAsset(url: url)
        seconds = try await asset.load(.duration).seconds
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            try Self.read(track, asset, [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]) { sample in
                guard let picture = CMSampleBufferGetImageBuffer(sample) else { return }
                pictures.append((sample.presentationTimeStamp.seconds, Self.look(picture)))
            }
        }
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return }
        var quiet = Double.infinity
        try Self.read(track, asset, [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 48_000,
        ]) { sample in
            let start = sample.outputPresentationTimeStamp.seconds
            guard let bytes = try sample.dataBuffer?.dataBytes() else { return }
            soundSeconds += Double(bytes.count / 4) / 48_000
            bytes.withUnsafeBytes { raw in
                for (index, value) in raw.bindMemory(to: Float.self).enumerated() {
                    peak = max(peak, Double(abs(value)))
                    // A tone begins with the first loud moment after a tenth of a second without one
                    guard abs(value) > 0.1 else { continue }
                    let time = start + Double(index) / 48_000
                    if quiet == .infinity || time - quiet > 0.1 { tones.append(time) }
                    quiet = time
                }
            }
        }
    }

    /// When the picture turns white.
    var flashes: [Double] {
        var found: [Double] = [], wasWhite = false
        for (time, look) in pictures {
            let isWhite = look.reduce(0, +) > look.count * 200
            if isWhite, !wasWhite { found.append(time) }
            wasWhite = isWhite
        }
        return found
    }

    /// The number of the picture that looks most like this one.
    func nearest(to look: Look) -> Int? {
        let distances = pictures.map { Self.distance($0.look, look) }
        return distances.min().flatMap(distances.firstIndex)
    }

    /// Whether the pictures are those of another copy, from this one on: the first is the very one, and all together fit worse when
    /// moved by one or more. Single ones can look like others after strong compression.
    func shows(_ other: SeenFile, from first: Int) -> Bool {
        guard let start = pictures.first, other.nearest(to: start.look) == first else { return false }
        let sums = (-5...5).map { step in
            pictures.indices.reduce(0) { sum, number in
                let index = min(max(0, first + number + step), other.pictures.count - 1)
                return sum + Self.distance(pictures[number].look, other.pictures[index].look)
            }
        }
        return sums.min() == sums[5]
    }

    static func distance(_ one: Look, _ other: Look) -> Int { zip(one, other).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } }

    private static func read(_ track: AVAssetTrack, _ asset: AVAsset, _ settings: [String: Any], _ use: (CMSampleBuffer) throws -> Void) throws {
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        try #require(reader.startReading(), "\(String(describing: reader.error))")
        while let sample = output.copyNextSampleBuffer() { try use(sample) }
        #expect(reader.status == .completed, "\(String(describing: reader.error))")
    }

    private static func look(_ picture: CVPixelBuffer) -> Look {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(picture) else { return [] }
        let width = CVPixelBufferGetWidth(picture), height = CVPixelBufferGetHeight(picture), row = CVPixelBufferGetBytesPerRow(picture)
        return (0..<768).map { cell in
            let left = cell % 32 * width / 32, top = cell / 32 * height / 24
            var sum = 0, count = 0
            for y in top..<top + height / 24 {
                for x in left..<left + width / 32 {
                    let pixel = base.advanced(by: y * row + x * 4).assumingMemoryBound(to: UInt8.self)
                    sum += Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])
                    count += 3
                }
            }
            return sum / max(1, count)
        }
    }
}
