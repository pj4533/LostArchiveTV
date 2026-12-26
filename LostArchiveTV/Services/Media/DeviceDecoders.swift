//
//  DeviceDecoders.swift
//  LostArchiveTV
//

import Foundation
import OSLog
import VideoToolbox

/// Which unusual kinds of picture this device decodes, found out by decoding one. Apple's own answer (`isDecodable`) is wrong both
/// ways.
///
/// Only success is remembered, and only until the app ends. A failure can come from one damaged picture or from too many decoders at
/// once, so it counts for the video it happened with and no other.
final class DeviceDecoders: @unchecked Sendable {
    static let shared = DeviceDecoders()

    enum Answer: Equatable, Sendable {
        case decodes
        /// The device has nothing for this kind.
        case hasNoDecoder
        /// Not known: the picture could not be had, or was not decoded for a reason that says nothing about the kind.
        case unknown
    }

    private let lock = NSLock()
    /// The largest picture that was decoded of each kind, in pixels.
    private var decoded: [String: Int] = [:]

    /// Whether such a picture was decoded before, not smaller than this one.
    func knows(_ picture: MediaKind.Picture) -> Bool {
        lock.withLock { decoded[Self.name(picture)].map { $0 >= picture.width * picture.height } ?? false }
    }

    /// - Parameters:
    ///   - sample: a keyframe, as it lies in an MP4 file.
    ///   - entry: how it is described there, as in `SampleEntry.box`.
    func test(_ picture: MediaKind.Picture, sample: Data, entry: Data) async -> Answer {
        if knows(picture) { return .decodes }
        do {
            _ = try await FirstPicture.decode(sample, entry: entry, header: Data(), seconds: 0)
            lock.withLock { decoded[Self.name(picture)] = max(picture.width * picture.height, decoded[Self.name(picture)] ?? 0) }
            return .decodes
        } catch {
            Logger.videoPlayback.notice("No picture of kind \(Self.name(picture), privacy: .public): \(String(describing: error), privacy: .public)")
            return Self.answer(to: error, for: picture)
        }
    }

    /// Takes the first picture of an MP4 or QuickTime film with an index. Other files are for whoever can open them.
    func test(_ kind: MediaKind, in source: any ByteRangeReader) async -> Answer {
        guard let picture = kind.picture, let size = kind.fileBytes, let place = kind.index else { return .unknown }
        if knows(picture) { return .decodes }
        do {
            let index = try await MP4Index.open(source, fileBytes: size, indexAt: place.lowerBound)
            let tracks = index.tracks.filter { $0.kind == .picture && $0.sampleCount > 0 }
            guard let track = tracks.first(where: \.isEnabled) ?? tracks.first,
                  let first = try await index.reader(for: track).samples(0..<1).first, first.isKey, index.holds(first), Int64(first.size) <= IndexedFilm.mostSample else { return .unknown }
            let sample = try await source.exactly(first.place..<first.place + Int64(first.size))
            let entry = try SampleEntry(track.descriptions, kind: .picture).completed(from: sample)
            return await test(picture, sample: sample, entry: entry.box)
        } catch {
            return .unknown
        }
    }

    static func answer(to error: Error, for picture: MediaKind.Picture) -> Answer {
        let status: OSStatus
        switch error as? FirstPicture.Failure {
        case .noDecoder(let code), .notDecoded(let code): status = code
        case nil: return .unknown
        }
        if [kVTCouldNotFindVideoDecoderErr, kVTVideoDecoderUnsupportedDataFormatErr].contains(status) { return .hasNoDecoder }
        // A decoder that knows H.264, but not this kind of it, calls the picture damaged. Of an ordinary kind, it is right.
        return picture.needsTest && [kVTVideoDecoderBadDataErr, Self.badData].contains(status) ? .hasNoDecoder : .unknown
    }

    /// `codecBadDataErr`, which has no name in Swift.
    static let badData: OSStatus = -8969

    /// What decides whether a decoder takes it. The size is looked at apart.
    private static func name(_ picture: MediaKind.Picture) -> String {
        let parts = [picture.profile, picture.chroma, picture.bitDepth].map { $0.map(String.init) ?? "?" }
        return ([picture.format] + parts).joined(separator: ".") + (picture.isLossless == true ? ".lossless" : "")
    }
}
