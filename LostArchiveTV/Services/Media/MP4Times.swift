//
//  MP4Times.swift
//  LostArchiveTV
//

import Foundation

/// When every sample of a track is decoded (`stts`). Held whole: the list of fragments needs the times of the whole film, and
/// films at a fixed rate have a handful of rows.
struct MP4Times: Sendable {
    /// Rows for 20 hours in which no two pictures last equally long.
    static let mostRows = 2_200_000

    let sampleCount: Int
    /// The time after the last sample.
    let end: Int64
    /// For each row its first sample, the time of that, and how long each of its samples lasts.
    private let firsts: [Int]
    private let starts: [Int64]
    private let durations: [Int64]

    /// Whether every sample lasts equally long.
    var fixedDuration: Int64? { durations.count == 1 ? durations.first : nil }

    /// - Parameter words: sample count and duration of every row.
    init(words: [UInt32], sampleCount: Int) throws {
        var firsts: [Int] = [], starts: [Int64] = [], durations: [Int64] = [], sample = 0, time: Int64 = 0
        for row in 0..<words.count / 2 where sample < sampleCount {
            let duration = Int64(words[2 * row + 1]), count = min(Int(words[2 * row]), sampleCount - sample)
            guard duration <= Int64(Int32.max) else { throw MP4Error.damaged("a sample ends before it begins") }
            guard count > 0 else { continue }
            if durations.last != duration {
                firsts.append(sample)
                starts.append(time)
                durations.append(duration)
            }
            sample += count
            time = try Checked.sum(time, try Checked.product(Int64(count), duration))
        }
        if sample < sampleCount {
            // Some writers forget the last sample. It lasts as long as the one before.
            guard let last = durations.last else { throw MP4Error.damaged("stts is empty") }
            time = try Checked.sum(time, try Checked.product(Int64(sampleCount - sample), last))
        }
        self.sampleCount = sampleCount
        self.firsts = firsts
        self.starts = starts
        self.durations = durations
        end = try Checked.time(time)
    }

    /// How long most samples last. Nil when they last no time at all.
    var usualDuration: Int64? {
        var counts: [Int64: Int] = [:]
        for (row, duration) in durations.enumerated() where duration > 0 {
            counts[duration, default: 0] += count(of: row)
        }
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    /// How long a packet of sound really lasts, when most of them have this duration. In units as rough as a millisecond, 21.33 are
    /// written as 21, 21 and 22.
    func trueDuration(_ usual: Int64) -> Double {
        let near = usual / 100 + 1
        var time: Int64 = 0, count: Int64 = 0
        for (row, duration) in durations.enumerated() where abs(duration - usual) <= near && usual > 1 {
            let samples = Int64(self.count(of: row))
            time += samples * duration
            count += samples
        }
        return count > 0 ? Double(time) / Double(count) : Double(usual)
    }

    /// Samples that follow each other and last equally long.
    struct Row: Sendable {
        let samples: Range<Int>
        let start: Int64
        let duration: Int64
    }

    /// All of them that have samples of a range, as far as they do.
    func rows(within samples: Range<Int>) -> some Sequence<Row> {
        let rows = samples.isEmpty || firsts.isEmpty ? 0..<0 : row(of: samples.lowerBound)..<row(of: samples.upperBound - 1) + 1
        return rows.lazy.map { row in
            let first = max(samples.lowerBound, firsts[row]), end = min(samples.upperBound, firsts[row] + count(of: row))
            return Row(samples: first..<max(first, end), start: time(of: first), duration: durations[row])
        }
    }

    private func count(of row: Int) -> Int { (row + 1 < firsts.count ? firsts[row + 1] : sampleCount) - firsts[row] }

    private func row(of sample: Int) -> Int { max(0, firsts.countUpTo(sample) - 1) }

    /// When a sample is decoded. For the number after the last one, the end.
    func time(of sample: Int) -> Int64 {
        guard sample > 0 else { return 0 }
        guard sample < sampleCount else { return end }
        let row = row(of: sample)
        return starts[row] + Int64(sample - firsts[row]) * durations[row]
    }

    /// Times and durations of a range that lies within the track.
    func rows(_ samples: Range<Int>) -> [(time: Int64, duration: Int64)] {
        guard !samples.isEmpty else { return [] }
        var row = row(of: samples.lowerBound)
        return samples.map { sample in
            while row + 1 < firsts.count, firsts[row + 1] <= sample { row += 1 }
            return (starts[row] + Int64(sample - firsts[row]) * durations[row], durations[row])
        }
    }

    /// The time and the duration of a sample, and the first one after it that does not last equally long.
    func stretch(from sample: Int) -> (time: Int64, duration: Int64, next: Int) {
        let row = row(of: sample)
        return (time(of: sample), durations[row], row + 1 < firsts.count ? firsts[row + 1] : sampleCount)
    }

    /// The first sample that is not decoded before a time. After the last one, the number of samples.
    func firstSample(from time: Int64) -> Int {
        guard time > 0, sampleCount > 0 else { return 0 }
        guard time < end else { return sampleCount }
        let row = max(0, starts.countBelow(time) - 1), next = row + 1 < firsts.count ? firsts[row + 1] : sampleCount
        guard durations[row] > 0 else { return next }
        let past = time - starts[row]
        return min(next, firsts[row] + Int(past / durations[row] + (past % durations[row] > 0 ? 1 : 0)))
    }
}
