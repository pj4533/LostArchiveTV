//
//  MP4SampleReader+Offsets.swift
//  LostArchiveTV
//

import Foundation

/// How much later than decoded the samples are shown.
extension MP4SampleReader {
    /// Pictures between two keyframes that are looked at to find or to test an order.
    private static let mostPictures = 4096
    /// Pictures are only read where the caller loads them anyway, or where they are few.
    private static let mostExtraBytes: Int64 = 8 << 20
    private static let mostBytes: Int64 = 64 << 20

    /// One offset for each sample, or none when there are no offsets.
    func offsets(of range: Range<Int>, places: [Place]) async throws -> [Int64] {
        guard let compositionRuns else { return [] }
        let group = wholeGroups(around: range)
        if let order {
            do {
                let found = try await orderedOffsets(of: range, places, in: group, order)
                orderWay = .shortcut
                return found
            } catch let refusal as ShortcutRefusal {
                if !refusal.isLocal {
                    self.order = nil
                    orderWay = .refused(refusal.reason)
                }
            }
        }
        while true {
            let (runs, isCounted) = try await compositionRuns.runs(for: range)
            if isCounted { return Self.offsets(range, from: runs) }
            if group.count <= Self.mostPictures {
                let (all, isCounted) = try await compositionRuns.runs(for: group)
                let offsets = Self.offsets(group, from: all)
                if isCounted || makesSense(offsets, for: group) {
                    return Array(offsets[range.lowerBound - group.lowerBound..<range.upperBound - group.lowerBound])
                }
            }
            await compositionRuns.distrustEnd()
        }
    }

    private static func offsets(_ range: Range<Int>, from runs: [MP4RunTable.Run]) -> [Int64] {
        var found: [Int64] = []
        found.reserveCapacity(range.count)
        for run in runs {
            let count = min(run.end, range.upperBound) - max(Int(run.first), range.lowerBound)
            if count > 0 { found.append(contentsOf: repeatElement(Int64(run.value), count: count)) }
        }
        return found
    }

    /// Whether offsets that were counted from the end can belong to these pictures. Shifted by one row they would show two pictures
    /// at once, leave a gap, or show another picture before the keyframe that it needs.
    private func makesSense(_ offsets: [Int64], for group: Range<Int>) -> Bool {
        guard keyframes != nil else { return false }
        let rows = times.rows(group), shown = zip(rows, offsets).map { $0.time + $1 }
        var start = 0
        while start < shown.count {
            let number = group.lowerBound + start
            let next = keyframes.map { frames in
                let index = frames.countUpTo(number)
                return index < frames.count ? min(frames[index], group.upperBound) : group.upperBound
            } ?? number + 1
            let part = shown[start..<next - group.lowerBound], sorted = part.sorted()
            guard sorted.first == part.first else { return false }
            for (one, two) in zip(sorted, sorted.dropFirst()) {
                guard two > one, times.fixedDuration.map({ two - one == $0 }) ?? true else { return false }
            }
            start = next - group.lowerBound
        }
        return true
    }
}

// MARK: - The order in the pictures themselves

extension MP4SampleReader {
    private func orderedOffsets(of range: Range<Int>, _ places: [Place], in group: Range<Int>, _ order: AVCPictureOrder) async throws -> [Int64] {
        guard group.count <= Self.mostPictures else { throw ShortcutRefusal("too many pictures between keyframes", isLocal: true) }
        let places = group == range ? places : try await self.places(of: group)
        let most = group == range ? Self.mostBytes : Self.mostExtraBytes
        guard places.reduce(0, { $0 + $1.size }) <= most else { throw ShortcutRefusal("too many bytes between keyframes", isLocal: true) }
        guard places.allSatisfy({ $0.place >= 0 && $0.place <= fileBytes - $0.size }) else {
            throw ShortcutRefusal("pictures that are not in the file", isLocal: true)
        }
        let ranks = try order.ranks(of: try await pictures(at: places, order))
        // The first picture of the film is also the first one shown, so its offset is the delay of all.
        guard let table = track.compositions else { return [] }
        let delay = Int64(Int32(bitPattern: try await table.words(0..<1, from: source)[1]))
        let rows = times.rows(group)
        let offsets = zip(rows, ranks).map { rows[$1].time - $0.time + delay }
        try await find(offsets, from: group.lowerBound, in: table)
        return Array(offsets[range.lowerBound - group.lowerBound..<range.upperBound - group.lowerBound])
    }

    /// Reads the headers of the pictures, in pieces of up to 1 MB and four at a time. Nothing of them is kept: whoever plays them reads
    /// the same bytes, and the store has them then.
    private func pictures(at places: [Place], _ order: AVCPictureOrder) async throws -> [AVCPictureOrder.Picture] {
        var parts: [(samples: Range<Int>, bytes: Range<Int64>)] = []
        for (index, sample) in places.enumerated() {
            let end = sample.place + sample.size
            if let last = parts.last, sample.place >= last.bytes.upperBound, sample.place - last.bytes.upperBound < 65_536,
               end - last.bytes.lowerBound <= 1 << 20 {
                parts[parts.count - 1] = (last.samples.lowerBound..<index + 1, last.bytes.lowerBound..<end)
            } else {
                parts.append((index..<index + 1, sample.place..<end))
            }
        }
        let source = source, pieces = parts
        return try await withThrowingTaskGroup(of: (Int, [AVCPictureOrder.Picture]).self) { group in
            var found = [[AVCPictureOrder.Picture]](repeating: [], count: pieces.count), next = 0
            func add() {
                guard next < pieces.count else { return }
                let piece = pieces[next], index = next
                next += 1
                group.addTask {
                    let bytes = MP4Bytes(try await source.exactly(piece.bytes))
                    return (index, try places[piece.samples].map {
                        let start = Int($0.place - piece.bytes.lowerBound)
                        return try order.picture(in: try bytes.part(start..<start + Int($0.size)))
                    })
                }
            }
            for _ in 0..<4 { add() }
            while let (index, pictures) = try await group.next() {
                found[index] = pictures
                add()
            }
            return found.flatMap { $0 }
        }
    }

    /// The table cannot be read at a sample, but it can be searched: near the estimated row there has to be a place with exactly the
    /// runs that these pictures give. So the pictures only tell where in the table they are, and nothing is taken on trust.
    private func find(_ offsets: [Int64], from sample: Int, in table: MP4Table) async throws {
        let runs = Self.runs(offsets.map { (1, $0) })
        // The first and the last run can go on in the pictures before and after.
        let wanted = Array(runs.dropFirst().dropLast())
        let known = foundRow.flatMap { abs($0.sample - sample) < 20_000 ? $0 : nil }
        let row = (known?.row ?? 0) + (sample - (known?.sample ?? 0)) * table.count / track.sampleCount
        for reach in known == nil ? [2048, 16_384, 65_536] : [256, 2048, 16_384] {
            let rows = max(0, min(row, table.count) - reach)..<min(table.count, max(0, row) + runs.count + reach)
            let words = try await table.words(rows, from: source)
            let near = Self.runs((0..<rows.count).map { (Int(words[2 * $0]), Int64(Int32(bitPattern: words[2 * $0 + 1]))) })
            guard !wanted.isEmpty else {
                // Too little to search for. The offsets have to occur at least.
                if Set(near.map(\.offset)).isSuperset(of: offsets) { return }
                continue
            }
            let last = near.count - wanted.count
            if last >= 0, let place = (0...last).first(where: { start in
                wanted.indices.allSatisfy { near[start + $0].count == wanted[$0].count && near[start + $0].offset == wanted[$0].offset }
            }) {
                foundRow = (sample, rows.lowerBound + near[place].row)
                return
            }
        }
        throw ShortcutRefusal("the table has other offsets")
    }

    /// Joins neighbours with the same offset. Some writers do it, others give every sample a row.
    private static func runs(_ rows: [(count: Int, offset: Int64)]) -> [(count: Int, offset: Int64, row: Int)] {
        var runs: [(count: Int, offset: Int64, row: Int)] = []
        for (index, row) in rows.enumerated() where row.count > 0 {
            if let last = runs.last, last.offset == row.offset { runs[runs.count - 1].count += row.count } else { runs.append((row.count, row.offset, index)) }
        }
        return runs
    }
}
