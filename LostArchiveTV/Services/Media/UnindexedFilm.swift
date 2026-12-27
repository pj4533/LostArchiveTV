//
//  UnindexedFilm.swift
//  LostArchiveTV
//

import AVFoundation
import Foundation
import VideoToolbox

/// A film whose index never arrived. Its pictures can be found, because each of them says how long it is. What describes them
/// (size, coding, pictures per second) was in the index only. Whole series were made with the same settings, so the few known ones
/// are tried, and one is right when a hundred pictures in a row decode without an error.
///
/// Sound cannot be played this way: its packets do not say how long they are. A film in which there is something besides pictures is
/// refused, so that no sound is lost without anybody noticing. Where the sound came last in the file, it did not arrive.
struct UnindexedFilm {
    struct Settings: Sendable {
        let name: String
        let picture: Data
        /// With the number of pictures per second in films with sound, and in those without.
        let sequence: Data
        let silentSequence: Data
        let rate: Double
        let silentRate: Double
    }

    /// No decoder is to be had now, for example because the app is in the background. Nothing is known against the film.
    struct NoDecoder: Error, Equatable {
        let status: OSStatus
    }

    struct Means: Sendable {
        var known = Settings.periscope
        /// Only tests change it, to refuse.
        var decoder: @Sendable (CMVideoFormatDescription) -> Result<VTDecompressionSession, NoDecoder> = { Self.decoder(for: $0) }

        static func decoder(for format: CMVideoFormatDescription) -> Result<VTDecompressionSession, NoDecoder> {
            var session: VTDecompressionSession?
            let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil, imageBufferAttributes: nil,
                                                      outputCallback: nil, decompressionSessionOut: &session)
            return session.map(Result.success) ?? .failure(NoDecoder(status: status))
        }
    }

    let source: any ByteRangeReader
    let content: any ByteRangeReader
    let size: Int64
    var means = Means()

    /// More are not looked at. A wrong description was noticed after 24 pictures at the latest.
    static let testedPictures = 100
    private static let testedBytes: Int64 = 4 << 20
    private static let countedBytes: Int64 = 1 << 18
    private static let countedParts: Int64 = 8

    func restored(_ media: Range<Int64>) async throws -> RestoredFile {
        let begin = media.lowerBound, promised = min(size, media.upperBound)
        let stream = UnitStream(content, film: begin..<promised)
        guard try await stream.beginning(from: begin) == begin else { throw MP4Error.noIndex }
        let tested = try await stream.units(in: begin..<min(promised, begin + Self.testedBytes)).prefix(Self.testedPictures + 1)
        guard tested.count > 10 else { throw MP4Error.noIndex }
        let arrived = try await arrived(begin..<promised)
        let end = try await lastUnit(begin..<arrived)
        guard let settings = try await settings(for: tested, end: end) else { throw MP4Error.unsupported("pictures of an unknown kind without an index") }

        // The place of the index is there, filled with zeros. That of a film with sound is larger: 54 whole films and the time codes in
        // damaged ones agree, but for one silent film. A mistake makes a film without sound run at 24 pictures instead of 18.
        let isSilent = media.upperBound < size && Double(media.count) / Double(size - media.upperBound) > 460
        let sequence = isSilent ? settings.silentSequence : settings.sequence, rate = isSilent ? settings.silentRate : settings.rate
        let head = [sequence, settings.picture].reduce(Data()) { $0 + UnitStream.startCode + $1 }
        var file = RestoredFile(.noIndex, [.made(head), .units(UnitStream(content, film: begin..<end), begin..<end)], content: content)
        // Rather too long: a film that ends early just ends
        file.seconds = try await pictures(in: begin..<end) / rate * 1.1
        file.hasLostSound = !isSilent
        return file
    }

    // MARK: - What arrived

    /// Where the zeros begin that fill the rest of an upload that stopped. In all known films they go on to the end.
    private func arrived(_ film: Range<Int64>) async throws -> Int64 {
        func isEmpty(_ place: Int64) async throws -> Bool {
            !(try await source.exactly(place..<min(film.upperBound, place + 256)).contains { $0 != 0 })
        }
        guard film.count > 1024, try await isEmpty(film.upperBound - 256) else { return film.upperBound }
        var low = film.lowerBound, high = film.upperBound - 256
        while high - low > 65_536 {
            // Several places at once: the answers come from far away
            let step = (high - low) / 8, places = (1...7).map { low + Int64($0) * step }
            let empty = try await withThrowingTaskGroup(of: Probe.self) { group in
                for place in places { group.addTask { Probe(place: place, isEmpty: try await isEmpty(place)) } }
                return try await group.reduce(into: [Probe]()) { $0.append($1) }.sorted { $0.place < $1.place }
            }
            let full = empty.last { !$0.isEmpty }?.place ?? low
            (low, high) = (full, empty.first { $0.place > full }?.place ?? high)
        }
        let rest = [UInt8](try await source.exactly(low..<min(film.upperBound, high + 256)))
        return low + Int64((rest.lastIndex { $0 != 0 } ?? 0) + 1)
    }

    private struct Probe: Sendable {
        let place: Int64
        let isEmpty: Bool
    }

    /// How many pictures there are, from counting them in equal parts all over the film. Their sizes differ by scene, often threefold.
    private func pictures(in film: Range<Int64>) async throws -> Double {
        let part = Self.countedBytes, places = Int64(film.count) / part
        guard places > Self.countedParts else { return Double(try await UnitStream(content, film: film).units(in: film).count) }
        let counts = try await withThrowingTaskGroup(of: Int.self) { group in
            for index in 0..<Self.countedParts {
                let from = film.lowerBound + (2 * index + 1) * places / (2 * Self.countedParts) * part
                group.addTask { [content] in try await UnitStream(content, film: film).units(in: from..<from + part).count }
            }
            return try await group.reduce(0, +)
        }
        return Double(counts) / Double(Self.countedParts * part) * Double(film.count)
    }

    /// Where the last whole picture ends.
    private func lastUnit(_ film: Range<Int64>) async throws -> Int64 {
        let stream = UnitStream(content, film: film)
        for back in [1, 4, 8] as [Int64] {
            let from = max(film.lowerBound, film.upperBound - back << 20)
            guard let first = try await stream.beginning(from: from) else { continue }
            let units = try await stream.units(in: first..<film.upperBound)
            guard let last = units.last else { continue }
            guard let end = UnitStream.end([UInt8](try await source.exactly(last..<last + 5)), at: last) else { continue }
            if end >= film.upperBound { return end == film.upperBound ? end : last }
            // The next one is cut off within its length, or it is no picture
            guard film.upperBound - end < 5 else { break }
            return end
        }
        throw MP4Error.unsupported("sound without an index")
    }

    // MARK: - What describes the pictures

    private func settings(for units: ArraySlice<Int64>, end: Int64) async throws -> Settings? {
        let places = units.filter { $0 < end }
        guard let first = places.first, let last = places.last else { return nil }
        let data = try await content.exactly(first..<last), means = means
        // Remarks for the decoder stand in front of the picture that they belong to
        var samples: [Data] = [], open = Data()
        for (place, next) in zip(places, places.dropFirst()) {
            let unit = data.subdata(in: Int(place - first)..<Int(next - first))
            open += unit
            guard [1, 5].contains(unit[4] & 31) else { continue }
            samples.append(open)
            open = Data()
        }
        return try await Task.detached(priority: .userInitiated) { [samples] in
            var refusal: NoDecoder?
            for settings in means.known {
                do {
                    if try Self.decodes(samples, settings, means) { return settings }
                } catch let error as NoDecoder {
                    refusal = error
                }
            }
            if let refusal { throw refusal }
            return nil
        }.value
    }

    /// Decoders notice a wrong description, because then the bits of a picture make no sense.
    ///
    /// - Throws: `NoDecoder` when that could not be found out.
    private static func decodes(_ samples: [Data], _ settings: Settings, _ means: Means) throws -> Bool {
        guard let format = try? CMVideoFormatDescription(h264ParameterSets: [settings.sequence, settings.picture]) else { return false }
        let session: VTDecompressionSession
        switch means.decoder(format) {
        case .success(let opened): session = opened
        case .failure(let error):
            // Only these are about the description. In the background there are others
            if [kVTCouldNotFindVideoDecoderErr, kVTVideoDecoderUnsupportedDataFormatErr].contains(error.status) { return false }
            throw error
        }
        defer { VTDecompressionSessionInvalidate(session) }
        let count = Decoded()
        for sample in samples {
            guard let bytes = try? CMBlockBuffer(length: sample.count, flags: .assureMemoryNow),
                  (try? sample.withUnsafeBytes { try bytes.replaceDataBytes(with: $0) }) != nil,
                  let buffer = try? CMSampleBuffer(dataBuffer: bytes, formatDescription: format, numSamples: 1, sampleTimings: [],
                                                   sampleSizes: [sample.count]) else { return false }
            let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: buffer, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
                count.add(status, image != nil)
            }
            count.failed(status)
            guard status == noErr else { break }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        if let lost = count.lost { throw NoDecoder(status: lost) }
        return count.good == samples.count
    }

    private final class Decoded: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var ended: OSStatus?
        /// The system took the decoder away. It is not the pictures.
        private static let losses = [kVTInvalidSessionErr, kVTVideoDecoderNotAvailableNowErr, kVTVideoDecoderMalfunctionErr, kVTAllocationFailedErr]

        func add(_ status: OSStatus, _ hasImage: Bool) {
            lock.withLock { count += status == noErr && hasImage ? 1 : 0 }
            failed(status)
        }

        func failed(_ status: OSStatus) {
            guard Self.losses.contains(status) else { return }
            lock.withLock { ended = status }
        }

        var good: Int { lock.withLock { count } }
        var lost: OSStatus? { lock.withLock { ended } }
    }
}
