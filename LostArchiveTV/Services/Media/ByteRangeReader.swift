//
//  ByteRangeReader.swift
//  LostArchiveTV
//

import Foundation

/// A file of which any part can be read. `RangeStore` is one, for the films of the Archive.
protocol ByteRangeReader: Sendable {
    /// The bytes of the range, all of them. Throws when they cannot be had.
    func bytes(_ range: Range<Int64>) async throws -> Data
}

extension ByteRangeReader {
    /// The bytes of the range. A reader that returns fewer or more is not trusted: every position after it would be wrong.
    func exactly(_ range: Range<Int64>) async throws -> Data {
        guard !range.isEmpty else { return Data() }
        let data = try await bytes(range)
        guard data.count == range.count else { throw MP4Error.cut("\(data.count) of \(range.count) bytes at \(range.lowerBound)") }
        return data
    }
}

/// Why a film cannot be played from its index. None of these is proof that the video cannot play another way. The texts are
/// for the log.
enum MP4Error: Error, Equatable {
    /// The file has no index, or its boxes cannot be followed to it.
    case noIndex
    /// The index, or a part of it, lies behind the end of the file.
    case cut(String)
    /// The index contradicts itself.
    case damaged(String)
    /// The samples are listed in many small indexes between the data, not in one.
    case fragmented
    /// The index is sound, but of a kind that is not read here.
    case unsupported(String)
    /// More than the app may hold in memory. Real films stay far below, so this protects from made-up numbers.
    case tooLarge(String)
}
