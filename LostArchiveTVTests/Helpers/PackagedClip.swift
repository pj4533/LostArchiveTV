#if canImport(Packager)
import AVFoundation
import Foundation
import Testing
@testable import LATV

/// A stored clip as a packaged film: from a web server, through the byte store and FFmpeg.
struct PackagedClip {
    let web: RangeServer
    let store: RangeStore
    let file: StoreFile
    let film: PackagedFilm

    /// - Parameter content: instead of the clip as it is.
    init(_ name: String, type: String, content: Data? = nil, start: Double = 0, statedSeconds: Double? = nil, delay: Double = 0,
         keptBytes: Int = PackagedFilm.keptBytes, priority: StorePriority = .current, converts: Bool = false,
         turns: ConverterTurn = ConverterTurn(), unindexed: UnindexedFilm.Means = UnindexedFilm.Means(),
         script: @escaping RangeServer.Script = { _ in .content }) async throws {
        let bytes = try content ?? Data(contentsOf: QueueTestClips.file(name, type: type))
        web = try await RangeServer(bytes, delay: delay, script: script)
        store = RangeStore(throttle: ArchiveThrottle(), disk: nil, cookie: { nil })
        file = StoreFile(identifier: UUID().uuidString, name: "film", mirrors: [try web.url()])
        film = PackagedFilm(file, start: start, statedSeconds: statedSeconds, store: store, priority: priority, keptBytes: keptBytes,
                            converts: converts, turns: turns, unindexed: unindexed)
    }

    /// What the player gets for a name.
    func served(_ name: String) async throws -> Data {
        let answer = try #require(await film.answer(for: name))
        var data = Data()
        while let next = try await answer.next() { data.append(next) }
        return data
    }

    /// The header and these pieces as one file for Apple's own reader.
    func file(of pieces: [Int]) async throws -> URL {
        var data = try await served(FragmentPlaylist.headerName)
        for piece in pieces { data += try await served(FragmentPlaylist.pieceName(piece)) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        try data.write(to: url)
        return url
    }
}

/// When the first fragment of each track begins. The reader for files counts from there, while a player that gets the
/// same fragments from a list goes by these times.
private struct FragmentTimes {
    private(set) var begins: [CMPersistentTrackID: Double] = [:]
    private var units: [Int: Double] = [:]
    private var track = 0

    init(_ file: Data) { read(file[...]) }

    private mutating func read(_ boxes: Data) {
        var rest = boxes
        while rest.count >= 8 {
            let size = Self.number(rest, at: 0, bytes: 4)
            guard size >= 8, size <= rest.count else { return }
            let content = rest.dropFirst(8).prefix(size - 8)
            // Version 1 has long times, version 0 short ones
            let isLong = content.first == 1
            switch String(decoding: rest.dropFirst(4).prefix(4), as: UTF8.self) {
            case "moov", "trak", "mdia", "moof", "traf": read(content)
            case "tkhd": track = Self.number(content, at: isLong ? 20 : 12, bytes: 4)
            case "mdhd": units[track] = Double(Self.number(content, at: isLong ? 20 : 12, bytes: 4))
            case "tfhd": track = Self.number(content, at: 4, bytes: 4)
            case "tfdt":
                let time = Double(Self.number(content, at: 4, bytes: isLong ? 8 : 4)), id = CMPersistentTrackID(track)
                if begins[id] == nil, let unit = units[track] { begins[id] = time / unit }
            default: break
            }
            rest = rest.dropFirst(size)
        }
    }

    private static func number(_ data: Data, at offset: Int, bytes: Int) -> Int {
        data.dropFirst(offset).prefix(bytes).reduce(0) { $0 << 8 | Int($1) }
    }
}

/// A picture in 32 by 24 grey dots, for telling whether two of them are the same.
struct Look: Equatable {
    static let width = 32, height = 24
    private(set) var dots: [Double]

    init(_ picture: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let width = CVPixelBufferGetWidth(picture), height = CVPixelBufferGetHeight(picture), line = CVPixelBufferGetBytesPerRow(picture)
        var dots = [Double](repeating: 0, count: Self.width * Self.height)
        if let base = CVPixelBufferGetBaseAddress(picture) {
            for y in 0..<Self.height {
                for x in 0..<Self.width {
                    let columns = x * width / Self.width..<max(x * width / Self.width + 1, (x + 1) * width / Self.width)
                    let rows = y * height / Self.height..<max(y * height / Self.height + 1, (y + 1) * height / Self.height)
                    var sum = 0
                    for row in rows {
                        for column in columns {
                            for part in 0..<3 { sum += Int(base.load(fromByteOffset: row * line + column * 4 + part, as: UInt8.self)) }
                        }
                    }
                    dots[y * Self.width + x] = Double(sum) / Double(3 * rows.count * columns.count)
                }
            }
        }
        self.dots = dots
    }

    var brightness: Double { dots.reduce(0, +) / Double(dots.count) }

    /// Mean difference of the dots, of 255.
    func distance(to other: Look) -> Double {
        zip(dots, other.dots).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(dots.count)
    }

    /// The same turned by a quarter, clockwise.
    var turned: Look {
        var copy = self
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let fromX = y * Self.width / Self.height, fromY = Self.height - 1 - x * Self.height / Self.width
                copy.dots[y * Self.width + x] = dots[fromY * Self.width + fromX]
            }
        }
        return copy
    }
}

/// What Apple's decoders make of a file.
struct DecodedFile {
    /// When each picture is shown, in order. The packager puts ten seconds before every film.
    private(set) var pictures: [Double] = []
    /// The same pictures, small and grey.
    private(set) var looks: [Look] = []
    private(set) var size = CGSize.zero
    /// When a loud moment begins after a quiet one.
    private(set) var beeps: [Double] = []
    /// When the first sound is heard that is not silence.
    private(set) var heardFrom = Double.infinity
    private(set) var loudness = -Double.infinity
    private(set) var soundSeconds = 0.0
    private(set) var soundFrom = Double.infinity

    static let lead = 10.0

    init(_ url: URL) async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url), begins = FragmentTimes(try Data(contentsOf: url)).begins
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            pictures = try Self.samples(of: track, in: asset, [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                .filter { sample in
                    guard let picture = CMSampleBufferGetImageBuffer(sample) else { return false }
                    looks.append(Look(picture))
                    return true
                }
                .map { $0.presentationTimeStamp.seconds + (begins[track.trackID] ?? .nan) - Self.lead }
            size = try await track.load(.naturalSize)
        }
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return }
        let begin = begins[track.trackID] ?? .nan
        var sum = 0.0, count = 0, quietSince = -Double.infinity
        for sample in try Self.samples(of: track, in: asset, [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]) {
            soundFrom = min(soundFrom, sample.presentationTimeStamp.seconds + begin - Self.lead)
            soundSeconds += sample.duration.seconds
            guard let bytes = try sample.dataBuffer?.dataBytes() else { continue }
            let channels = Int(sample.formatDescription?.audioStreamBasicDescription?.mChannelsPerFrame ?? 1)
            let rate = sample.formatDescription?.audioStreamBasicDescription?.mSampleRate ?? 1
            bytes.withUnsafeBytes { raw in
                for (index, value) in raw.bindMemory(to: Float.self).enumerated() where abs(value) > 0.05 {
                    let time = sample.presentationTimeStamp.seconds + begin - Self.lead + Double(index / channels) / rate
                    heardFrom = min(heardFrom, time)
                    guard abs(value) > 0.2 else { continue }
                    if time - quietSince > 0.3 { beeps.append(time) }
                    quietSince = time
                }
            }
            bytes.withUnsafeBytes { raw in
                for value in raw.bindMemory(to: Float.self) { sum += Double(value * value) }
                count += raw.count / 4
            }
        }
        if count > 0, sum > 0 { loudness = 10 * log10(sum / Double(count)) }
    }

    private static func samples(of track: AVAssetTrack, in asset: AVAsset, _ settings: [String: Any]) throws -> [CMSampleBuffer] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        try #require(reader.startReading(), "\(String(describing: reader.error))")
        var samples: [CMSampleBuffer] = []
        while let sample = output.copyNextSampleBuffer() { samples.append(sample) }
        #expect(reader.status == .completed, "\(String(describing: reader.error))")
        return samples
    }
}
#endif
