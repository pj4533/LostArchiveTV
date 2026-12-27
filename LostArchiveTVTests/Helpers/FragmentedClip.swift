import AVFoundation
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import LATV

/// A video in fragments of four seconds, made by the system's own encoder.
struct FragmentedClip: Sendable {
    let header: Data
    let pieces: [Data]
    let seconds: [Double]

    /// All pieces in a row, like a file on a server.
    var content: Data { pieces.reduce(header, +) }
    var length: Double { seconds.reduce(0, +) }
    var bytesPerSecond: Double { Double(pieces.reduce(0) { $0 + $1.count }) / length }

    /// Where each piece is in `content`.
    var places: [Range<Int64>] {
        var start = Int64(header.count)
        return pieces.map { defer { start += Int64($0.count) }; return start..<(start + Int64($0.count)) }
    }

    /// 40 seconds with picture and sound.
    static func shared() async throws -> FragmentedClip { try await made.value }
    private static let made = Task { try await make() }

    private struct Trouble: Error { let reason: String }

    private final class Collector: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var header = Data(), pieces: [Data] = [], seconds: [Double] = []

        func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData data: Data, segmentType: AVAssetSegmentType,
                         segmentReport: AVAssetSegmentReport?) {
            lock.withLock {
                guard segmentType == .separable else { return header = data }
                // The encoder ends with a trace of sound in a piece without a picture
                guard let picture = segmentReport?.trackReports.first(where: { $0.mediaType == .video }), picture.duration > .zero else { return }
                pieces.append(data)
                seconds.append(picture.duration.seconds)
            }
        }

        var clip: FragmentedClip { lock.withLock { FragmentedClip(header: header, pieces: pieces, seconds: seconds) } }
    }

    private static func make() async throws -> FragmentedClip {
        let source = AVURLAsset(url: try await QueueTestClips.shared.clip(seconds: 40))
        let reader = try AVAssetReader(asset: source)
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(value: 4, timescale: 1)
        writer.initialSegmentStartTime = .zero
        let collector = Collector()
        writer.delegate = collector

        var copies: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for track in try await source.load(.tracks) {
            // The system cuts only what it encodes itself
            let isPicture = track.mediaType == .video
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: isPicture ? [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ] : [AVFormatIDKey: kAudioFormatLinearPCM])
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: isPicture ? [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 120,
                AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 10, AVVideoAverageBitRateKey: 400_000],
            ] : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22050, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000])
            reader.add(output)
            writer.add(input)
            copies.append((output, input))
        }
        // Not `#require`: with a stored error of that kind, all tests but the first would pass
        guard reader.startReading(), writer.startWriting() else { throw Trouble(reason: "\(String(describing: writer.error))") }
        writer.startSession(atSourceTime: .zero)
        while !copies.isEmpty {
            for (index, (output, input)) in copies.enumerated().reversed() where input.isReadyForMoreMediaData {
                if let sample = output.copyNextSampleBuffer() {
                    input.append(sample)
                } else {
                    input.markAsFinished()
                    copies.remove(at: index)
                }
            }
            try await Task.sleep(for: .microseconds(100))
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw Trouble(reason: "\(String(describing: writer.error))") }
        let clip = collector.clip
        guard clip.pieces.count == 10, !clip.header.isEmpty, clip.seconds.allSatisfy({ $0 > 1 }) else {
            throw Trouble(reason: "\(clip.seconds)")
        }
        return clip
    }
}

extension FragmentedClip {
    /// A fragment whose pictures and sound are nonsense. Its first part, which describes them, is sound.
    @Sendable static func withBrokenContent(_ piece: Data) -> Data {
        guard let name = piece.range(of: Data("mdat".utf8)) else { return piece }
        return piece[..<name.upperBound] + RangeServer.content(piece.endIndex - name.upperBound)
    }
}

/// The clip as a film of the app: its bytes come from a web server through the byte store.
actor FragmentedFilm: StoredFilm {
    let ledger = PieceLedger()
    let clip: FragmentedClip
    private let store: RangeStore
    private let file: StoreFile
    private let damage: @Sendable (Data) -> Data
    /// When each piece was complete, in `systemUptime`.
    private(set) var builtAt: [Int: Double] = [:]
    /// The pieces that the player has asked for, in order.
    private(set) var asked: [Int] = []

    /// - Parameter damage: changes every piece on its way to the player.
    init(_ clip: FragmentedClip, at url: URL, store: RangeStore, damage: @escaping @Sendable (Data) -> Data = { $0 }) {
        self.clip = clip
        self.store = store
        self.damage = damage
        file = StoreFile(identifier: UUID().uuidString, name: "film.mp4", mirrors: [url], size: Int64(clip.content.count))
    }

    func open() {
        if ledger.piece(at: 0) == nil { ledger.open(seconds: clip.seconds) }
    }

    func build(from seconds: Double) async throws {
        while !ledger.stretch(from: seconds).isEnough {
            let first = ledger.piece(at: seconds) ?? 0
            _ = try await make(first + ledger.stretch(from: seconds).pieces)
        }
    }

    func answer(for name: String) -> MediaAnswer? {
        if name == FragmentPlaylist.name { return .playlist(FragmentPlaylist.text(seconds: clip.seconds)) }
        if name == FragmentPlaylist.headerName { return MediaAnswer(clip.header, type: MediaAnswer.fragmentType) }
        guard let piece = FragmentPlaylist.piece(named: name), clip.pieces.indices.contains(piece) else { return nil }
        asked.append(piece)
        ledger.ask(piece)
        return .later(type: MediaAnswer.fragmentType, length: clip.pieces[piece].count) { try await self.make(piece) }
    }

    private func make(_ piece: Int) async throws -> Data {
        ledger.ask(piece)
        let data = try await store.bytes(clip.places[piece], of: file, priority: .current)
        if builtAt[piece] == nil { builtAt[piece] = ProcessInfo.processInfo.systemUptime }
        ledger.built(piece)
        return damage(data)
    }
}
