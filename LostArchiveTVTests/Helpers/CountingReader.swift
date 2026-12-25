//
//  CountingReader.swift
//  LostArchiveTVTests
//

import Foundation
@testable import LATV

/// A film in memory. It counts what is read of it.
actor CountingReader: ByteRangeReader {
    struct Outside: Error {}

    nonisolated let size: Int64
    private let read: @Sendable (Range<Int64>) -> Data
    private(set) var bytesRead: Int64 = 0
    private(set) var reads: [Range<Int64>] = []

    init(size: Int64, read: @escaping @Sendable (Range<Int64>) -> Data) {
        self.size = size
        self.read = read
    }

    init(_ data: Data) {
        self.init(size: Int64(data.count)) { data.subdata(in: Int($0.lowerBound)..<Int($0.upperBound)) }
    }

    init(_ url: URL) throws { self.init(try Data(contentsOf: url)) }

    func bytes(_ range: Range<Int64>) async throws -> Data {
        guard range.lowerBound >= 0, range.upperBound <= size else { throw Outside() }
        bytesRead += Int64(range.count)
        reads.append(range)
        await Task.yield()     // calls overlap here, as they do with a real store
        return read(range)
    }

    func reset() { (bytesRead, reads) = (0, []) }

    func bytesRead(in place: Range<Int64>) -> Int64 {
        reads.reduce(0) { $0 + Int64($1.clamped(to: place).count) }
    }
}
