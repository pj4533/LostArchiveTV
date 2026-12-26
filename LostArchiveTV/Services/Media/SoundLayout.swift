//
//  SoundLayout.swift
//  LostArchiveTV
//

import Foundation

/// Where every packet of sound goes in the fragments, so that they lie one right after the other.
///
/// AVPlayer plays them like that in any case, whatever their times say, up to the next jump. What was left of a pause would make all
/// sound behind it come early, and the next pause still more. So nothing is left: a pause gets as many packets of silence as bring the
/// sound nearest to its time, counting from the start of the film, and the sound itself is moved by the rest, less than a packet. A
/// packet that makes the sound too late is left out.
struct SoundLayout: Sendable {
    /// Packets between two pauses.
    struct Stretch: Equatable, Sendable {
        let first: Int
        /// So many packets of silence come before it.
        let silence: Int64
        /// When its first packet is played. The others follow it without a gap.
        let start: Double
    }

    /// Sound that is early is noticed sooner than sound that is late. Only packets of more than twice this length are ever later than that.
    private static let mostEarlySeconds = 0.032

    /// The first one has no silence of its own.
    let stretches: [Stretch]
    private let firsts: [Int]
    let leftOut: Set<Int>
    /// How long a packet lasts, not rounded.
    let duration: Double

    /// A damaged index can say anything.
    private static let mostChanges = 1_000_000

    /// Nil when the times make no sense at all.
    ///
    /// - Parameter sound: the packets of the film.
    init?(_ times: MP4Times, sound: Range<Int>, timescale: Int64) {
        guard let usual = times.usualDuration else { return nil }
        let duration = times.trueDuration(usual), early = min(duration / 2, Self.mostEarlySeconds * Double(timescale)), slack = duration / 16
        // Between these nothing is changed
        let latest = early - duration - slack, earliest = early + slack
        var stretches: [Stretch] = [], leftOut: Set<Int> = []
        // When the next packet is played, with nothing between it and the one before
        var place = Double(times.time(of: sound.lowerBound)), isNew = true
        for row in times.rows(within: sound) {
            var number = row.samples.lowerBound
            while number < row.samples.upperBound {
                let time = Double(row.start + Int64(number - row.samples.lowerBound) * row.duration)
                guard stretches.count + leftOut.count < Self.mostChanges else { return nil }
                if time - place < latest {
                    leftOut.insert(number)
                    isNew = true
                    number += 1
                    continue
                }
                let silence = time - place > earliest ? ((time - place - early) / duration).rounded(.up) : 0
                place += silence * duration
                if isNew || silence > 0 { stretches.append(Stretch(first: number, silence: Int64(silence), start: place)) }
                isNew = false
                // On to the next packet for which that may not be true any more
                let growth = Double(row.duration) - duration, off = time - place
                let room = growth > 0 ? (earliest - off) / growth : growth < 0 ? (latest - off) / growth : .infinity
                let step = min(row.samples.upperBound - number, room < 1e9 ? max(1, Int(room)) : .max)
                place += Double(step) * duration
                number += step
            }
        }
        guard !stretches.isEmpty else { return nil }
        self.stretches = stretches
        firsts = stretches.map(\.first)
        self.leftOut = leftOut
        self.duration = duration
    }

    /// Whether AVPlayer would play some of the sound more than 45 ms early, because nothing fills its pauses. A jump begins anew.
    static func isEarlyWithoutSilence(_ times: MP4Times, sound: Range<Int>, timescale: Int64) -> Bool {
        guard let usual = times.usualDuration else { return false }
        let duration = times.trueDuration(usual)
        var place = Double(times.time(of: sound.lowerBound)), least = 0.0, most = 0.0
        for row in times.rows(within: sound) where !row.samples.isEmpty {
            let off = Double(row.start) - place, last = off + Double(row.samples.count - 1) * (Double(row.duration) - duration)
            least = min(least, off)
            most = max(most, off - least, last - min(least, last))
            least = min(least, last)
            place += Double(row.samples.count) * duration
        }
        return most > 0.045 * Double(timescale)
    }

    /// When a packet is played that belongs to this stretch, and so many packets before it.
    func time(of number: Int, in stretch: Int, before count: Int64 = 0) -> Int64 {
        Int64((stretches[stretch].start + Double(Int64(number - stretches[stretch].first) - count) * duration).rounded())
    }

    /// The number of the stretch that a packet belongs to, unless it is left out.
    func stretch(of number: Int) -> Int { max(0, firsts.countUpTo(number) - 1) }

    /// The first packet from this one on that is not left out.
    func kept(from number: Int) -> Int {
        var number = number
        while leftOut.contains(number) { number += 1 }
        return number
    }
}
