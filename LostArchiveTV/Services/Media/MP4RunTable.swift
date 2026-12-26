//
//  MP4RunTable.swift
//  LostArchiveTV
//

import Foundation

/// A table whose rows each stand for many samples (`stsc`, `ctts`). At which sample a row begins is only known by adding up from
/// one end. So a long table is read from the nearer end, as far as it is needed.
///
/// Calls can overlap: a part that two of them load is added once.
actor MP4RunTable {
    enum Kind: Sendable { case chunks(count: Int), compositions }

    struct Run: Sendable {
        let first: UInt32
        let count: UInt32
        /// Samples in each chunk, or the composition offset.
        let value: Int32
        /// The first chunk, counted from 0.
        let chunk: UInt32
        let description: UInt32

        var end: Int { Int(first) + Int(count) }
    }

    private static let mostPartRows = 131_072
    /// Rows for 20 hours in which every picture has its own.
    private static let mostRows = 2_200_000

    private let table: MP4Table
    private let kind: Kind
    private let sampleCount: Int
    private let source: any ByteRangeReader
    private var part: Int
    /// Rows from the start of the table, and rows from its end. The first sample after the head, and the first of the tail.
    private var head: [Run] = []
    private var headRows = 0
    private var headEnd = 0
    private var tail: [Run] = []
    private var tailRow: Int
    private var tailStart: Int
    private var trustsEnd = true

    init(table: MP4Table, kind: Kind, sampleCount: Int, source: any ByteRangeReader, limits: MP4Limits) {
        self.table = table
        self.kind = kind
        self.sampleCount = sampleCount
        self.source = source
        part = table.count <= limits.wholeRows ? max(1, table.count) : max(1, limits.partRows)
        tailRow = table.count
        tailStart = sampleCount
    }

    /// The runs that hold the samples. `isCounted` tells that they were counted from the start, which cannot be wrong. From the end
    /// they are right only if the rows add up to the number of samples, so the caller has to test what follows from them.
    func runs(for samples: Range<Int>) async throws -> (runs: [Run], isCounted: Bool) {
        while true {
            if samples.upperBound <= headEnd { return (Self.pick(samples, from: head), true) }
            if trustsEnd, samples.lowerBound >= tailStart { return (Self.pick(samples, from: tail), false) }
            guard headRows + table.count - tailRow < Self.mostRows else { throw MP4Error.tooLarge("a table of \(table.count) rows") }
            guard headRows < table.count else { throw MP4Error.damaged("\(headEnd) of \(sampleCount) samples have a row") }
            // The part between both ends is missing on one side or the other. Few rows are left where few samples are. What one more
            // part completes is counted from the start, which needs no test.
            if !trustsEnd || table.count - headRows <= part || samples.upperBound - headEnd <= tailStart - samples.lowerBound || tailRow == 0 {
                try await growHead()
            } else {
                try await growTail()
            }
        }
    }

    /// The end of the table is of no use. From now on everything is counted from the start.
    func distrustEnd() {
        trustsEnd = false
        tail = []
        tailRow = table.count
        tailStart = sampleCount
    }

    private static func pick(_ samples: Range<Int>, from runs: [Run]) -> [Run] {
        var low = 0, high = runs.count
        while low < high {
            let middle = (low + high) / 2
            if runs[middle].end <= samples.lowerBound { low = middle + 1 } else { high = middle }
        }
        return Array(runs[low...].prefix { Int($0.first) < samples.upperBound })
    }

    private func nextPart() -> Int {
        defer { part = min(max(part, Self.mostPartRows), part * 2) }
        return part
    }

    private func growHead() async throws {
        let first = headRows, last = min(table.count, first + nextPart())
        let rows = try await read(first..<last)
        guard headRows == first else { return }
        var sample = headEnd, runs: [Run] = []
        runs.reserveCapacity(rows.count)
        for row in rows where sample < sampleCount {
            let count = min(row.samples, sampleCount - sample)
            if count > 0 { runs.append(row.run(first: sample, count: count)) }
            sample += count
        }
        head += runs
        headRows = last
        headEnd = sample
    }

    private func growTail() async throws {
        let last = tailRow, first = max(0, last - nextPart())
        let rows = try await read(first..<last)
        guard trustsEnd, tailRow == last else { return }
        var sample = tailStart, runs: [Run] = []
        runs.reserveCapacity(rows.count)
        for row in rows.reversed() {
            guard row.samples <= sample else { return distrustEnd() }
            sample -= row.samples
            if row.samples > 0 { runs.append(row.run(first: sample, count: row.samples)) }
        }
        // Everything was read and samples are left over: the rows do not add up.
        guard first > 0 || sample == 0 else { return distrustEnd() }
        tail = runs.reversed() + tail
        tailRow = first
        tailStart = sample
    }

    private struct Row {
        let samples: Int
        let value: Int32
        let chunk: UInt32
        let description: UInt32

        func run(first: Int, count: Int) -> Run {
            Run(first: UInt32(first), count: UInt32(count), value: value, chunk: chunk, description: description)
        }
    }

    private func read(_ rows: Range<Int>) async throws -> [Row] {
        guard case .chunks(let chunkCount) = kind else {
            let words = try await table.words(rows, from: source)
            return (0..<rows.count).map { Row(samples: Int(words[2 * $0]), value: Int32(bitPattern: words[2 * $0 + 1]), chunk: 0, description: 0) }
        }
        // The row after the last one tells where its run of chunks ends.
        let hasNext = rows.upperBound < table.count
        let words = try await table.words(rows.lowerBound..<rows.upperBound + (hasNext ? 1 : 0), from: source)
        return try (0..<rows.count).map { index in
            let first = Int(words[3 * index]), each = Int(words[3 * index + 1])
            let next = index + 1 < rows.count || hasNext ? Int(words[3 * index + 3]) : chunkCount + 1
            guard first >= 1, next > first, next <= chunkCount + 1, each > 0, each <= Int(Int32.max) else {
                throw MP4Error.damaged("row \(rows.lowerBound + index) of stsc")
            }
            let (samples, overflow) = (next - first).multipliedReportingOverflow(by: each)
            guard !overflow else { throw MP4Error.damaged("row \(rows.lowerBound + index) of stsc") }
            return Row(samples: samples, value: Int32(each), chunk: UInt32(first - 1), description: words[3 * index + 2])
        }
    }
}
