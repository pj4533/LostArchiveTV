//
//  RestoredFile.swift
//  LostArchiveTV
//

import Foundation

/// A damaged film as an intact file: bytes that were made anew, and bytes of the file as it is. Whoever reads films reads it like
/// any other. `DamagedFilm` makes it. Nothing is written anywhere.
struct RestoredFile: ByteRangeReader {
    enum Damage: String, Sendable {
        /// The index names many positions before the first byte of the file.
        case onlyTheEnd
        /// The first bytes belong to something else, for example to the web page of a server in trouble.
        case startOverwritten
        /// The pictures are there, and nothing that describes them.
        case noIndex
    }

    enum Part: Sendable {
        case made(Data)
        case original(Range<Int64>)
        /// H.264 pictures, each of them after its length. The lengths become start codes, which take the same four bytes.
        case units(UnitStream, Range<Int64>)

        var count: Int64 {
            switch self {
            case .made(let data): Int64(data.count)
            case .original(let range), .units(_, let range): Int64(range.count)
            }
        }
    }

    let damage: Damage
    let size: Int64
    /// How long the film is, for files that do not say it themselves. An estimate.
    var seconds: Double?
    /// The film had sound, and none of it is in the file. For the log, and for whoever decides whether to offer such a film.
    var hasLostSound = false

    private let parts: [(start: Int64, part: Part)]
    private let content: any ByteRangeReader

    init(_ damage: Damage, _ parts: [Part], content: any ByteRangeReader) {
        self.damage = damage
        self.content = content
        var place: Int64 = 0, placed: [(Int64, Part)] = []
        for part in parts where part.count > 0 {
            placed.append((place, part))
            place += part.count
        }
        self.parts = placed
        size = place
    }

    func bytes(_ range: Range<Int64>) async throws -> Data {
        guard range.lowerBound >= 0, range.upperBound <= size else { throw RangeStoreError.outside(size: size) }
        guard !range.isEmpty else { return Data() }
        var data = Data(capacity: range.count)
        for (start, part) in parts where start < range.upperBound && start + part.count > range.lowerBound {
            let wanted = max(range.lowerBound, start) - start..<min(range.upperBound, start + part.count) - start
            switch part {
            case .made(let bytes): data.append(bytes.subdata(in: Int(wanted.lowerBound)..<Int(wanted.upperBound)))
            case .original(let place): data.append(try await content.exactly(place.lowerBound + wanted.lowerBound..<place.lowerBound + wanted.upperBound))
            case .units(let stream, let place): data.append(try await stream.exactly(place.lowerBound + wanted.lowerBound..<place.lowerBound + wanted.upperBound))
            }
        }
        return data
    }
}
