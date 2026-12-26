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
         known: [UnindexedFilm.Settings] = UnindexedFilm.Settings.periscope,
         script: @escaping RangeServer.Script = { _ in .content }) async throws {
        let bytes = try content ?? Data(contentsOf: QueueTestClips.file(name, type: type))
        web = try await RangeServer(bytes, delay: delay, script: script)
        store = RangeStore(throttle: ArchiveThrottle(), disk: nil, cookie: { nil })
        file = StoreFile(identifier: UUID().uuidString, name: "film", mirrors: [try web.url()])
        film = PackagedFilm(file, start: start, statedSeconds: statedSeconds, store: store, known: known)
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

/// What Apple's decoders make of a file.
struct DecodedFile {
    /// When each picture is shown, in order. The packager puts ten seconds before every film.
    private(set) var pictures: [Double] = []
    private(set) var loudness = -Double.infinity
    private(set) var soundSeconds = 0.0
    private(set) var soundFrom = Double.infinity

    static let lead = 10.0

    init(_ url: URL) async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url), begins = FragmentTimes(try Data(contentsOf: url)).begins
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            pictures = try Self.samples(of: track, in: asset, [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                .filter { CMSampleBufferGetImageBuffer($0) != nil }
                .map { $0.presentationTimeStamp.seconds + (begins[track.trackID] ?? .nan) - Self.lead }
        }
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return }
        let begin = begins[track.trackID] ?? .nan
        var sum = 0.0, count = 0
        for sample in try Self.samples(of: track, in: asset, [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]) {
            soundFrom = min(soundFrom, sample.presentationTimeStamp.seconds + begin - Self.lead)
            soundSeconds += sample.duration.seconds
            guard let bytes = try sample.dataBuffer?.dataBytes() else { continue }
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
