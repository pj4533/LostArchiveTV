//
//  MP4Boxes.swift
//  LostArchiveTV
//

import Foundation

struct MP4Box {
    let type: String
    let start: Int64
    /// What follows the header.
    let body: Range<Int64>
    var end: Int64 { body.upperBound }
}

/// Follows the boxes of a file with small reads. Tables are stepped over, whatever their size.
struct MP4BoxReader {
    /// Headers lie close together, so a few are read at once.
    private static let windowBytes: Int64 = 1024
    /// Far more than any film has. A file of nothing but tiny boxes must come to an end.
    private static let mostBoxes = 20_000

    let source: any ByteRangeReader
    let size: Int64
    private var window = Data()
    private var windowStart: Int64 = 0
    private var boxes = 0

    init(source: any ByteRangeReader, size: Int64) {
        self.source = source
        self.size = size
    }

    mutating func read(_ range: Range<Int64>, most: Int = 1 << 20) async throws -> Data {
        guard range.lowerBound >= 0, range.upperBound <= size else { throw MP4Error.cut("bytes up to \(range.upperBound) of \(size)") }
        guard range.count <= most else { throw MP4Error.tooLarge("a box of \(range.count) bytes") }
        if range.count > Self.windowBytes { return try await source.exactly(range) }
        if range.lowerBound < windowStart || range.upperBound > windowStart + Int64(window.count) {
            window = try await source.exactly(range.lowerBound..<min(size, range.lowerBound + Self.windowBytes))
            windowStart = range.lowerBound
        }
        let first = Int(range.lowerBound - windowStart)
        return try MP4Bytes(window).part(first..<first + range.count)
    }

    /// The box at a place, or nil where a list of boxes ends. Its end can lie behind `end`: the caller knows what that means.
    mutating func box(at start: Int64, end: Int64) async throws -> MP4Box? {
        guard start >= 0, start <= end - 8 else { return nil }
        boxes += 1
        guard boxes <= Self.mostBoxes else { throw MP4Error.tooLarge("more than \(Self.mostBoxes) boxes") }
        let head = MP4Bytes(try await read(start..<min(end, start + 16)))
        var length = Int64(try head.u32(0)), header: Int64 = 8
        if length == 1 {
            length = try head.u64(8)
            header = 16
        } else if length == 0 {
            length = end - start
        }
        guard length >= header else { throw MP4Error.damaged("a box of \(length) bytes") }
        return MP4Box(type: try head.tag(4), start: start, body: start + header..<(try Checked.sum(start, length)))
    }

    /// The boxes inside a box of the index.
    mutating func children(of range: Range<Int64>) async throws -> [MP4Box] {
        var found: [MP4Box] = [], place = range.lowerBound
        while place <= range.upperBound - 8 {
            // QuickTime ends some lists with a zero, which is no box.
            if try MP4Bytes(try await read(place..<place + 4)).u32(0) == 0 { break }
            guard let box = try await box(at: place, end: range.upperBound) else { break }
            guard box.end <= range.upperBound else { throw MP4Error.damaged("\(box.type) is longer than the box around it") }
            found.append(box)
            place = box.end
        }
        return found
    }

    /// The index of the film, `moov`.
    mutating func findIndex() async throws -> MP4Box {
        var place: Int64 = 0
        while true {
            let next: MP4Box?
            do {
                next = try await box(at: place, end: size)
            } catch MP4Error.damaged {
                throw MP4Error.noIndex
            }
            guard let next else { throw MP4Error.noIndex }
            if next.type == "moov" { return next }
            place = next.end
        }
    }
}
