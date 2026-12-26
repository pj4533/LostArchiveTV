//
//  UnitStream.swift
//  LostArchiveTV
//

import Foundation

/// H.264 pictures as they lie in an MP4 file, one after the other, read without an index. In front of each unit is its length. Here it
/// is a start code instead, so that a reader of plain H.264 finds the pictures from any place on.
actor UnitStream: ByteRangeReader {
    /// A stretch of units that were followed one by one.
    private struct Walk {
        var starts: [Int64]
        /// Where the unit after the last one begins.
        var next: Int64
    }

    static let startCode = Data([0, 0, 0, 1])
    /// So many units have to follow each other before a place counts as the beginning of one. By chance that happens once in 10^15
    /// places.
    private static let proof = 4
    private static let largest = 4_000_000

    private let source: any ByteRangeReader
    private let film: Range<Int64>
    private var walks: [Walk] = []

    /// - Parameter film: where the units lie. A unit begins at its first byte.
    init(_ source: any ByteRangeReader, film: Range<Int64>) {
        self.source = source
        self.film = film
        walks = [Walk(starts: [], next: film.lowerBound)]
    }

    // MARK: - Reading

    func bytes(_ range: Range<Int64>) async throws -> Data {
        guard film.lowerBound <= range.lowerBound, range.upperBound <= film.upperBound else { throw RangeStoreError.outside(size: film.upperBound) }
        // The length of the last unit can go on behind the range
        let loaded = range.lowerBound..<min(film.upperBound, range.upperBound + 5)
        var data = try await source.exactly(loaded)
        for start in try await units(in: range, Window(loaded, data)) {
            for (index, byte) in Self.startCode.enumerated() {
                let place = start + Int64(index) - range.lowerBound
                if place >= 0, place < range.count { data[data.startIndex + Int(place)] = byte }
            }
        }
        return data.prefix(range.count)
    }

    /// Where the units begin whose lengths touch the range.
    func units(in range: Range<Int64>) async throws -> [Int64] {
        try await units(in: range, Window(range.lowerBound..<range.lowerBound, Data()))
    }

    private func units(in range: Range<Int64>, _ window: Window) async throws -> [Int64] {
        let first = max(film.lowerBound, range.lowerBound - 3)
        var walk = walks.last { ($0.starts.first ?? $0.next) <= first && $0.next >= first } ?? Walk(starts: [], next: -1)
        if walk.next < 0 {
            guard let found = try await beginning(from: first, window) else { return [] }
            walk = Walk(starts: [], next: found)
        }
        while walk.next < range.upperBound {
            guard walk.next <= film.upperBound - 5 else { break }
            if let end = Self.end(try await header(walk.next, window), at: walk.next) {
                walk.starts.append(walk.next)
                walk.next = end
            } else {
                // Something else lies between the pictures. The reader sees it as part of the last one
                keep(walk)
                guard let found = try await beginning(from: walk.next + 1, window) else { break }
                walk = Walk(starts: walk.starts.filter { $0 >= first }, next: found)
            }
        }
        keep(walk)
        return Array(walk.starts[walk.starts.countBelow(first)...].prefix { $0 < range.upperBound })
    }

    private func keep(_ walk: Walk) {
        let begin = walk.starts.first ?? walk.next
        // Two readers can have followed the same units, one of them further
        if let same = walks.firstIndex(where: { ($0.starts.first ?? $0.next) == begin }) {
            if walks[same].next < walk.next { walks[same] = walk }
            return
        }
        walks.append(walk)
        walks.sort { ($0.starts.first ?? $0.next) < ($1.starts.first ?? $1.next) }
    }

    // MARK: - Finding a unit

    /// The first unit that begins at a place or after it. Nil when there is none within a few megabytes.
    func beginning(from place: Int64) async throws -> Int64? {
        try await beginning(from: place, Window(place..<place, Data()))
    }

    private func beginning(from place: Int64, _ window: Window) async throws -> Int64? {
        let limit = min(film.upperBound, place + Int64(Self.largest) + 5)
        var from = place, held = window
        while from <= limit - 5 {
            if !held.range.contains(from) || held.range.upperBound < min(limit, from + 5) {
                let part = from..<min(limit, from + 131_072)
                held = Window(part, try await source.exactly(part))
            }
            // The first byte of a length is always zero
            guard let zero = held.zero(from: from) else {
                from = held.range.upperBound
                continue
            }
            from = zero
            guard from <= limit - 5 else { break }
            guard held.range.upperBound >= from + 5 else { continue }
            if Self.end(held.header(from), at: from) != nil, try await isBeginning(from, held) { return from }
            from += 1
        }
        return nil
    }

    private func isBeginning(_ place: Int64, _ window: Window) async throws -> Bool {
        var place = place
        for unit in 0..<Self.proof {
            // The film can end before the proof does
            guard place <= film.upperBound - 5 else { return place == film.upperBound || unit >= 2 }
            guard let end = Self.end(try await header(place, window), at: place) else { return false }
            place = end
        }
        return true
    }

    private func header(_ place: Int64, _ window: Window) async throws -> [UInt8] {
        if window.range.lowerBound <= place, place + 5 <= window.range.upperBound { return window.header(place) }
        return [UInt8](try await source.exactly(place..<place + 5))
    }

    /// Where a unit ends that begins with these five bytes. Nil when no unit does.
    static func end(_ header: [UInt8], at place: Int64) -> Int64? {
        guard header.count == 5 else { return nil }
        let length = header[0..<4].reduce(0) { $0 << 8 | Int($1) }
        let type = header[4] & 31, isReference = header[4] & 0x60 != 0
        guard length >= 2, length <= largest, header[4] & 0x80 == 0 else { return nil }
        // Pictures, and what can stand between them. Some may be references and some must be
        switch type {
        case 1: break
        case 5, 7, 8: guard isReference else { return nil }
        case 6, 9, 10, 11, 12: guard !isReference else { return nil }
        default: return nil
        }
        return place + 4 + Int64(length)
    }

    private struct Window {
        let range: Range<Int64>
        let data: Data

        init(_ range: Range<Int64>, _ data: Data) {
            self.range = range
            self.data = data
        }

        func header(_ place: Int64) -> [UInt8] {
            let first = data.startIndex + Int(place - range.lowerBound)
            return [UInt8](data[first..<first + 5])
        }

        func zero(from place: Int64) -> Int64? {
            let first = data.startIndex + Int(place - range.lowerBound)
            return data[first...].firstIndex(of: 0).map { range.lowerBound + Int64($0 - data.startIndex) }
        }
    }
}
