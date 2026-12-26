//
//  MP4Stretch.swift
//  LostArchiveTV
//

import Foundation

/// Samples of one track that lie one after the other in the file, and are equally large and equally long. In uncompressed sound
/// every moment is a sample, millions in a minute, and a chunk of them is one stretch.
struct MP4Stretch: Equatable, Sendable {
    /// All others are like it, but for their number, time and place.
    var first: MP4Sample
    var count: Int

    var place: Int64 { first.place }
    var endPlace: Int64 { first.place + Int64(count) * Int64(first.size) }
    /// When its last sample is no longer shown or heard.
    var endTime: Int64 { first.time + first.offset + Int64(count) * first.duration }

    /// The samples from a number on, counted within the stretch.
    private func part(_ range: Range<Int>) -> MP4Stretch {
        let skipped = Int64(range.lowerBound)
        return MP4Stretch(first: MP4Sample(number: first.number + range.lowerBound, time: first.time + skipped * first.duration, duration: first.duration,
                                           offset: first.offset, place: first.place + skipped * Int64(first.size), size: first.size, isKey: first.isKey,
                                           description: first.description), count: range.count)
    }

    /// What can be played without a gap: from the first sample on that ends after a moment and lies within the bytes, up to the
    /// next one that does not lie there.
    static func rest(of stretches: [MP4Stretch], after moment: Int64, within bytes: Range<Int64>) -> [MP4Stretch] {
        var found: [MP4Stretch] = []
        for stretch in stretches {
            let size = Int64(stretch.first.size), count = Int64(stretch.count)
            let before = bytes.lowerBound - stretch.place, room = bytes.upperBound - stretch.place
            // So many of them lie too early in the file, and so many end before that
            let missing = before <= 0 ? 0 : size > 0 ? min(count, (before + size - 1) / size) : count
            let fitting = room < 0 ? 0 : size > 0 ? min(count, room / size) : count
            if found.isEmpty {
                let past = moment - stretch.first.time, duration = stretch.first.duration
                let over = past < 0 ? 0 : duration > 0 ? min(count, past / duration) : count
                guard max(missing, over) < fitting else { continue }
                found.append(stretch.part(Int(max(missing, over))..<Int(fitting)))
            } else {
                guard missing == 0, fitting > 0 else { break }
                found.append(stretch.part(0..<Int(fitting)))
            }
            if fitting < count { break }
        }
        return found
    }
}

extension MP4SampleReader {
    /// The whole track.
    func stretches() async throws -> [MP4Stretch] {
        guard case .fixed(let size) = track.sizes, keyframes == nil, track.compositions == nil, track.sampleCount > 0 else {
            return try await samples(0..<track.sampleCount).map { MP4Stretch(first: $0, count: 1) }
        }
        guard chunks.count <= Self.mostSamples else { throw MP4Error.tooLarge("\(chunks.count) chunks at once") }
        var (runs, isCounted) = try await chunkRuns.runs(for: 0..<track.sampleCount)
        if !isCounted {
            await chunkRuns.distrustEnd()
            runs = try await chunkRuns.runs(for: 0..<track.sampleCount).runs
        }
        let places = try await chunks.places(0..<chunks.count)
        var found: [MP4Stretch] = []
        for run in runs {
            var sample = Int(run.first), chunk = Int(run.chunk)
            while sample < run.end {
                guard chunk < places.count else { throw MP4Error.damaged("samples without a chunk") }
                let end = min(run.end, sample + Int(run.value))
                var place = places[chunk]
                while sample < end {
                    let (time, duration, next) = times.stretch(from: sample), count = min(end, next) - sample
                    guard found.count < Self.mostSamples else { throw MP4Error.tooLarge("more than \(found.count) stretches") }
                    found.append(MP4Stretch(first: MP4Sample(number: sample, time: time, duration: duration, offset: 0, place: place, size: size,
                                                             isKey: true, description: Int(run.description)), count: count))
                    place = try Checked.sum(place, try Checked.product(Int64(count), Int64(size)))
                    sample += count
                }
                chunk += 1
            }
        }
        return found
    }
}
