//
//  SilentPackets.swift
//  LostArchiveTV
//

import Foundation

/// Fills the sound of a fragment with silence where it has none: before it begins, in its pauses and behind its end.
///
/// AVPlayer plays the packets of a film one right after the other, whatever their times say. A gap would make all sound behind it come
/// early, up to the next jump. So a pause consists of as many packets as fit best, and they are counted back from the sound behind it,
/// through all fragments between. What is left over lies where the silence begins: nowhere before the first sound, and else it is at
/// most half a packet, 11 ms in most films.
struct SilentPackets: Sendable {
    /// The place of silence, which is not in the file.
    static let nowhere: Int64 = -1

    let packet: Data
    /// How long a packet lasts, in the time of the track. Longer ones have a pause behind them.
    let duration: Int64
    let times: MP4Times
    /// The packets of the whole film.
    let sound: Range<Int>
    /// All packets of a fragment may take so many bytes.
    let mostBytes: Int64
    /// So much may be missing behind the last sound of the film.
    let moment: Int64

    /// - Parameters:
    ///   - samples: the packets of the fragment, which are those with the numbers of `range`.
    ///   - start, end: the fragment.
    /// - Returns: also when the last packet ends.
    func filled(_ samples: [MP4Sample], _ range: Range<Int>, from start: Int64, to end: Int64) throws -> ([MP4Sample], Int64) {
        var filled: [MP4Sample] = [], ends = start
        /// - Parameter count: so many packets of silence are in front of the sound.
        func add(before sound: Int64, count: Int64) throws {
            // So many of them begin in this fragment or later, and so many later
            let from = min(count, (sound - start) / duration), later = sound < end ? 0 : min(from, (sound - end) / duration)
            filled += try silence(from: sound - from * duration, count: from - later)
            ends = sound - later * duration
        }

        let isOver = range.lowerBound >= sound.upperBound
        if !isOver, times.time(of: range.lowerBound) > start {
            let isFirst = range.lowerBound <= sound.lowerBound
            try add(before: times.time(of: range.lowerBound), count: isFirst ? .max : pause(after: range.lowerBound - 1))
        }
        for sample in samples {
            filled.append(sample.size > 0 ? sample : silence(at: sample.time, sample.duration))
            ends = sample.time + sample.duration
            let count = pause(after: sample.number)
            guard count > 0 else { continue }
            if sample.number + 1 < sound.upperBound { try add(before: ends, count: count) } else { ends = sample.time + duration }
        }
        if range.upperBound >= sound.upperBound, end - ends > moment || filled.isEmpty {
            filled += try silence(from: ends, count: max(1, (end - ends) / duration))
            ends = max(end, ends + duration)
        }
        if filled.isEmpty { (filled, ends) = ([silence(at: start, duration)], start + duration) }
        return (filled, ends)
    }

    /// The packets of silence that fit best between a packet and the next one.
    private func pause(after number: Int) -> Int64 {
        let rest = times.time(of: number + 1) - times.time(of: number) - duration
        return rest > 0 ? (rest + duration / 2) / duration : 0
    }

    private func silence(from start: Int64, count: Int64) throws -> [MP4Sample] {
        guard count <= mostBytes / Int64(packet.count + 100) else { throw MP4Error.tooLarge("\(count) packets of silence") }
        return (0..<count).map { silence(at: start + $0 * duration, duration) }
    }

    private func silence(at time: Int64, _ duration: Int64) -> MP4Sample {
        MP4Sample(number: -1, time: time, duration: duration, offset: 0, place: Self.nowhere, size: packet.count, isKey: true, description: 1)
    }
}
