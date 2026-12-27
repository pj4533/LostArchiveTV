//
//  MP4SampleReader+Places.swift
//  LostArchiveTV
//

import Foundation

extension MP4SampleReader {
    struct Place {
        let place: Int64
        let size: Int64
        let description: Int
    }

    func places(of range: Range<Int>) async throws -> [Place] {
        if let fit {
            do {
                let found = try await fittedPlaces(of: range, fit)
                chunkWay = .shortcut
                return found
            } catch let refusal as ShortcutRefusal {
                if !refusal.isLocal {
                    self.fit = nil
                    chunkWay = .refused(refusal.reason)
                }
            }
        }
        while true {
            let (runs, isCounted) = try await chunkRuns.runs(for: range)
            if isCounted || isChunkEndProven { return try await tablePlaces(of: range, runs) }
            if try await fitsItsChunks(range.lowerBound, runs) {
                isChunkEndProven = true
            } else {
                await chunkRuns.distrustEnd()
            }
        }
    }

    private func fittedPlaces(of range: Range<Int>, _ fit: MP4ChunkFit) async throws -> [Place] {
        let chunks = try await fit.chunks(for: range)
        guard let first = chunks.first?.firstSample else { throw ShortcutRefusal("no chunk was found near the place") }
        let sizes = try await track.sizes.read(first..<range.upperBound, from: source)
        var found: [Place] = [], place: Int64 = 0, next = 0
        found.reserveCapacity(range.count)
        for (index, size) in sizes.enumerated() {
            if next < chunks.count, chunks[next].firstSample == first + index {
                place = chunks[next].place
                next += 1
            }
            if first + index >= range.lowerBound { found.append(Place(place: place, size: size, description: 1)) }
            place = try Checked.sum(place, size)
        }
        return found
    }

    private static func chunk(of sample: Int, in run: MP4RunTable.Run) -> (chunk: Int, first: Int) {
        let index = (sample - Int(run.first)) / Int(run.value)
        return (Int(run.chunk) + index, Int(run.first) + index * Int(run.value))
    }

    private func tablePlaces(of range: Range<Int>, _ runs: [MP4RunTable.Run]) async throws -> [Place] {
        guard let firstRun = runs.first, let lastRun = runs.last else { throw MP4Error.damaged("samples without a chunk") }
        let (firstChunk, firstSample) = Self.chunk(of: range.lowerBound, in: firstRun)
        let lastChunk = Self.chunk(of: range.upperBound - 1, in: lastRun).chunk
        async let sizeRows = track.sizes.read(range, from: source)
        async let before = bytes(in: firstChunk, from: firstSample, to: range.lowerBound)
        let starts = try await chunks.places(firstChunk..<lastChunk + 1)
        guard starts.count == lastChunk - firstChunk + 1 else { throw MP4Error.damaged("samples without a chunk") }
        let sizes = try await sizeRows

        var found: [Place] = [], inside = try await before, chunk = firstChunk, sample = range.lowerBound
        found.reserveCapacity(range.count)
        for run in runs {
            while sample < min(run.end, range.upperBound) {
                let (current, first) = Self.chunk(of: sample, in: run)
                if current != chunk { (chunk, inside) = (current, 0) }
                for number in sample..<min(first + Int(run.value), run.end, range.upperBound) {
                    let size = sizes[number - range.lowerBound]
                    found.append(Place(place: try Checked.sum(starts[chunk - firstChunk], inside), size: size, description: Int(run.description)))
                    inside = try Checked.sum(inside, size)
                    sample = number + 1
                }
            }
        }
        marks.append(Mark(chunk: chunk, sample: sample, bytes: inside))
        if marks.count > 8 { marks.removeFirst() }
        return found
    }

    /// The bytes of a chunk before one of its samples.
    private func bytes(in chunk: Int, from first: Int, to sample: Int) async throws -> Int64 {
        if case .fixed(let size) = track.sizes { return try Checked.product(Int64(sample - first), Int64(size)) }
        let mark = marks.filter { $0.chunk == chunk && $0.sample <= sample && $0.sample >= first }.max { $0.sample < $1.sample }
        var place = mark?.sample ?? first, sum = mark?.bytes ?? 0
        while place < sample {
            let next = min(sample, place + 65_536)
            for size in try await track.sizes.read(place..<next, from: source) { sum = try Checked.sum(sum, size) }
            place = next
        }
        return sum
    }

    /// Whether runs that were counted from the end put the samples into chunks that they fill exactly.
    private func fitsItsChunks(_ sample: Int, _ runs: [MP4RunTable.Run]) async throws -> Bool {
        guard let chunkLengths, let each = runs.first.map({ Int($0.value) }), case .rows = track.sizes else { return false }
        // The length of the very last chunk is not known, so near the end of the film the test begins earlier.
        let wanted = 12, start = min(sample, max(0, track.sampleCount - (wanted + 4) * each))
        let end = min(track.sampleCount, start + (wanted + 1) * each)
        guard end - start <= 1 << 16 else { return false }
        let tested = try await chunkRuns.runs(for: start..<end).runs
        guard let run = tested.first else { return false }
        let (chunk, first) = Self.chunk(of: start, in: run)
        let lengths: [Int64?]
        do {
            lengths = try await chunkLengths.lengths(chunk..<min(chunks.count, chunk + wanted)).lengths
        } catch is ShortcutRefusal {
            return false
        }
        let sizes = try await track.sizes.read(first..<end, from: source)
        // Equal sizes fit everywhere and prove nothing.
        guard Set(sizes).count >= 4 else { return false }
        var place = first, index = 0
        for run in tested {
            while index < lengths.count, place < run.end, place + Int(run.value) <= end {
                let next = place + Int(run.value)
                guard sizes[place - first..<next - first].reduce(0, +) == lengths[index] else { return false }
                (place, index) = (next, index + 1)
            }
        }
        return index >= 4
    }
}
