//
//  SilentPackets.swift
//  LostArchiveTV
//

import Foundation

/// Fills the sound of a fragment with silence where it has none: before it begins, in its pauses and behind its end.
///
/// All packets lie one right after the other, in each fragment and from one to the next, as `SoundLayout` says. Silence is counted back
/// from the sound behind it, through all fragments between. Before the first sound, what is left over lies where the film begins.
struct SilentPackets: Sendable {
    /// The place of silence, which is not in the file.
    static let nowhere: Int64 = -1

    let packet: Data
    let layout: SoundLayout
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
        var filled: [MP4Sample] = []
        /// The silence between this packet and the one before it, as far as it begins in the fragment.
        func addSilence(before stretch: Int, isHere: Bool) throws {
            let most = stretch == 0 ? .max : layout.stretches[stretch].silence, first = layout.stretches[stretch].first
            func count(from time: Int64) -> Int64 { min(most, Int64(max(0, (layout.stretches[stretch].start - Double(time)) / layout.duration))) }
            let from = count(from: start), later = isHere ? 0 : count(from: end)
            guard from > later else { return }
            filled += try silence(from: from, to: later) { layout.time(of: first, in: stretch, before: $0) }
        }

        let stretches = layout.stretches
        var stretch = layout.stretch(of: range.lowerBound)
        for sample in samples where !layout.leftOut.contains(sample.number) {
            if stretch + 1 < stretches.count, stretches[stretch + 1].first <= sample.number { stretch += 1 }
            if stretches[stretch].first == sample.number { try addSilence(before: stretch, isHere: true) }
            // One that is stated to last until the end of a pause does not
            let time = layout.time(of: sample.number, in: stretch), duration = layout.time(of: sample.number + 1, in: stretch) - time
            filled.append(sample.size > 0 ? sample.moved(to: time, duration: duration) : silence(at: time, duration))
        }
        let next = layout.kept(from: range.upperBound)
        let later = layout.stretch(of: next)
        if next < sound.upperBound, stretches[later].first == next { try addSilence(before: later, isHere: false) }

        var ends = filled.last.map { $0.time + $0.duration } ?? start
        if next >= sound.upperBound, end - ends > moment || filled.isEmpty {
            let count = max(1, Int64(Double(end - ends) / layout.duration))
            filled += try silence(from: count, to: 0) { ends + Int64((Double(count - $0) * layout.duration).rounded()) }
            ends = max(end, (filled.last?.time ?? ends) + Int64(layout.duration.rounded()))
        }
        if filled.isEmpty {
            filled = [silence(at: start, Int64(layout.duration.rounded()))]
            ends = start + filled[0].duration
        }
        return (filled, ends)
    }

    /// Packets from so many before a sound to so many before it. `time` says when each of them begins.
    private func silence(from: Int64, to: Int64, _ time: (Int64) -> Int64) throws -> [MP4Sample] {
        guard from - to <= mostBytes / Int64(packet.count + 100) else { throw MP4Error.tooLarge("\(from - to) packets of silence") }
        return stride(from: from, to: to, by: -1).map { silence(at: time($0), time($0 - 1) - time($0)) }
    }

    private func silence(at time: Int64, _ duration: Int64) -> MP4Sample {
        MP4Sample(number: -1, time: time, duration: duration, offset: 0, place: Self.nowhere, size: packet.count, isKey: true, description: 1)
    }
}
