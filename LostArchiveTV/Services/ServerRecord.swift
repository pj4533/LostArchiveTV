//
//  ServerRecord.swift
//  LostArchiveTV
//

import Foundation

/// Remembers how fast the Internet Archive's servers were lately, to begin with the ones that are faster now.
///
/// Most items are on two servers: their own (`dn800302.us.archive.org`) and one with a copy (`dn710701.ca.archive.org`).
/// Which of the two is faster changes within an evening, for all items at once. So the app compares the two groups by
/// the loads it makes anyway. A sample counts for a few minutes. With too few of them the groups take turns, which is how
/// the slower one gets another chance.
final class ServerRecord: @unchecked Sendable {
    static let shared = ServerRecord()

    /// How long a load says something about the next ones.
    private static let lifetime = 5 * 60.0
    /// Loads that tell enough about a group. More of them count when there are more.
    private static let enough = 2
    private static let most = 8

    private struct Sample {
        let seconds: Double
        let date: Double
    }

    private let lock = NSLock()
    private let group: @Sendable (URL) -> String?
    private let now: @Sendable () -> Double
    private var samples: [String: [Sample]] = [:]
    private var turns = 0

    init(group: @escaping @Sendable (URL) -> String? = { ServerRecord.group(of: $0) },
         now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.group = group
        self.now = now
    }

    /// `us` or `ca`. Nil for the permanent address, which can lead to any server.
    static func group(of url: URL) -> String? {
        let labels = (url.host ?? "").lowercased().split(separator: ".")
        return labels.count == 4 && labels.suffix(2) == ["archive", "org"] ? String(labels[1]) : nil
    }

    /// Loading takes longer for long videos, because their index is larger: at the median 2.3 s for five minutes of film
    /// and 4.3 s for twenty, from the same servers. Dividing by this makes loads comparable.
    static func scale(duration: Double?) -> Double { 1 + max(0, duration ?? 600) / 1800 }

    /// - Parameter seconds: from the start of the load until the video could play, or until it was given up.
    func note(_ url: URL, seconds: Double, duration: Double?) {
        guard let group = group(url) else { return }
        lock.withLock {
            let sample = Sample(seconds: seconds / Self.scale(duration: duration), date: now())
            samples[group] = Array(((samples[group] ?? []) + [sample]).suffix(Self.most))
        }
    }

    /// How long a load of this length usually takes from the faster group. Nil when too little is known.
    func usualSeconds(duration: Double?) -> Double? {
        let best = lock.withLock { samples.keys.compactMap { median($0) }.min() }
        return best.map { $0 * Self.scale(duration: duration) }
    }

    /// The same sources with the servers of each file in the order to try them. The permanent address stays the last.
    func ordered(_ sources: [PlaybackSource]) -> [PlaybackSource] {
        var result = sources
        lock.withLock {
            turns += 1
            for name in Set(sources.map(\.file.name)) {
                let places = sources.indices.filter { sources[$0].file.name == name && sources[$0].directURL.flatMap(group) != nil }
                guard places.count > 1 else { continue }
                let speeds = places.map { median(sources[$0].directURL.flatMap(group) ?? "") }
                // Unknown ones take turns, with each other and with the best known one
                let unknown = zip(places, speeds).filter { $1 == nil }.map(\.0)
                let known = zip(places, speeds).compactMap { place, speed in speed.map { (place, $0) } }
                    .sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.0)
                let shift = unknown.isEmpty ? 0 : turns % unknown.count
                let rotated = Array(unknown[shift...] + unknown[..<shift])
                let order = known.isEmpty || turns.isMultiple(of: 2) ? rotated + known : known + rotated
                for (place, chosen) in zip(places, order) { result[place] = sources[chosen] }
            }
        }
        return result
    }

    private func median(_ group: String) -> Double? {
        let fresh = (samples[group] ?? []).filter { now() - $0.date < Self.lifetime }.map(\.seconds).sorted()
        guard fresh.count >= Self.enough else { return nil }
        return (fresh[(fresh.count - 1) / 2] + fresh[fresh.count / 2]) / 2
    }

    /// For the log.
    var summary: String {
        lock.withLock {
            samples.keys.sorted().map { "\($0):\(median($0).map { String(format: "%.1f", $0) } ?? "?")" }.joined(separator: ",")
        }
    }
}
