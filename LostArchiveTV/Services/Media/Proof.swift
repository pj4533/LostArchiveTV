//
//  Proof.swift
//  LostArchiveTV
//

import Foundation

/// Shows that a video cannot be played at all. The only reason to pass one over for good.
///
/// Nothing outside this file can make one. There are only the functions below, each of which checks its evidence. A time limit,
/// a number of attempts, an error of AVPlayer and a server in trouble are no evidence.
struct Proof: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case takenDown, noVideoInItem, everyVideoPrivate
        /// No server that should have the file has it, or gives it to anybody.
        case goneEverywhere(statuses: [Int])
        case nothingInside(Finding)
        case noDecoderForIt(tried: [PlaybackMethod])
    }

    struct Rules: Equatable, Sendable {
        /// Seconds between two answers that count as two. A server in trouble gives the same wrong answer twice in a second.
        var gap = 30.0
    }

    let reason: Reason
    fileprivate init(_ reason: Reason) { self.reason = reason }

    /// The list of files said so, or the item itself. That does not change when the app comes back a minute later.
    var isFromMetadata: Bool {
        switch reason {
        case .takenDown, .noVideoInItem, .everyVideoPrivate: return true
        case .goneEverywhere, .nothingInside, .noDecoderForIt: return false
        }
    }

    /// Short, stable text for `EVT` log lines.
    var logName: String {
        switch reason {
        case .goneEverywhere(let statuses): return "goneEverywhere_" + statuses.map(String.init).joined(separator: "_")
        case .nothingInside(let finding): return "nothingInside_\(finding.rawValue)"
        case .noDecoderForIt: return "noDecoderForIt"
        case .takenDown, .noVideoInItem, .everyVideoPrivate: return "\(reason)"
        }
    }
}

// MARK: - The metadata

/// What the metadata service said about one item. Times are system uptimes in seconds.
struct MetadataEvidence: Sendable {
    enum Answer: Equatable, Sendable {
        /// "is_dark": the Archive says itself that it took the item down.
        case dark
        /// A complete list of files, without a video.
        case noVideo
        /// A complete list of files, in which every video is private.
        case allPrivate
        /// No list of files. That is how an unknown item looks, and also a service in trouble.
        case empty(at: Double)
    }

    var answers: [Answer] = []
    /// When the service gave a proper answer about another item.
    var controls: [Double] = []
    /// The Archive refuses this device as a whole.
    var isBlocked = false
}

extension Proof {
    static func from(metadata evidence: MetadataEvidence, rules: Rules = Rules()) -> Proof? {
        if evidence.answers.contains(.dark) { return Proof(.takenDown) }
        if evidence.answers.contains(.noVideo) { return Proof(.noVideoInItem) }
        if evidence.answers.contains(.allPrivate) { return Proof(.everyVideoPrivate) }
        guard !evidence.isBlocked else { return nil }
        let times = evidence.answers.compactMap { answer in if case .empty(let time) = answer { return time } else { return nil } }
        guard let first = times.min(), let last = times.max(), last - first >= rules.gap,
              evidence.controls.contains(where: { $0 > first && $0 < last }) else { return nil }
        return Proof(.takenDown)
    }
}

// MARK: - The servers

/// What the servers said when the app asked them for the first byte of a video.
struct StatusEvidence: Sendable {
    struct Look: Equatable, Sendable {
        let at: Double
        /// For every address of every copy that the metadata names. Nil: no answer.
        let statuses: [URL: Int?]
        /// The server that gave the answer, where that is not the one in the address. The permanent one leads to others.
        var hosts: [URL: String] = [:]

        func host(_ url: URL) -> String { hosts[url] ?? url.host ?? "" }
        /// The servers that have, or may have, the file and do not give it to this client.
        var refusing: Set<String> { Set(statuses.filter { $0.value == 401 || $0.value == 403 }.keys.map(host)) }
    }

    var looks: [Look] = []
    /// When fresh metadata named these servers.
    var listings: [Double] = []
    /// When a host served a file of another item.
    var served: [String: [Double]] = [:]
    /// Hosts of which this client knows no other item, so that nobody can ask them for one.
    var strangers: Set<String> = []
    /// When the permanent address of another item led to its file. That speaks for this client at a stranger too.
    var elsewhere: [Double] = []
    var isBlocked = false
}

extension Proof {
    static func from(statuses evidence: StatusEvidence, rules: Rules = Rules()) -> Proof? {
        guard !evidence.isBlocked, let first = evidence.looks.min(by: { $0.at < $1.at }), let last = evidence.looks.max(by: { $0.at < $1.at }),
              last.at - first.at >= rules.gap, !first.statuses.isEmpty, !last.statuses.isEmpty,
              evidence.listings.contains(where: { $0 > first.at && $0 < last.at }) else { return nil }
        var found = Set<Int>()
        for look in [first, last] {
            for (url, status) in look.statuses {
                switch status {
                case 404?, 410?: break
                case 401?, 403?:
                    // Whoever is blocked gets this for everything
                    let host = look.host(url)
                    let times = (evidence.served[host] ?? []) + (evidence.strangers.contains(host) ? evidence.elsewhere : [])
                    guard times.contains(where: { $0 > first.at && $0 < last.at }) else { return nil }
                default: return nil
                }
                if let status { found.insert(status) }
            }
        }
        return Proof(.goneEverywhere(statuses: found.sorted()))
    }
}

// MARK: - The bytes

/// What was found in the bytes of a file.
struct ByteEvidence: Sendable {
    let finding: Finding
    /// The whole file was read, or every box of it, and the lengths were right.
    let isComplete: Bool
}

/// What happened to the picture of a video, in every way that was tried.
struct DecodeEvidence: Sendable {
    /// For each copy, the methods that failed with all the data they needed. One that failed for memory is not among them.
    var tried: [String: Set<PlaybackMethod>] = [:]
    /// Different places in the film at which decoding failed.
    var places = 0
    /// The device decoded another video in the same minute.
    var didDecodeAnother = false
}

extension Proof {
    static func from(bytes evidence: ByteEvidence) -> Proof? {
        evidence.isComplete && evidence.finding == .nothingInside ? Proof(.nothingInside(evidence.finding)) : nil
    }

    /// The ways that a build needs before it may say this. A list of byte ranges was measured and is not built.
    private static let everyMethod = Set(PlaybackMethod.allCases).subtracting([.transport])

    static func from(decoding evidence: DecodeEvidence, enabled: Set<PlaybackMethod>) -> Proof? {
        guard enabled.isSuperset(of: everyMethod), evidence.places >= 3, evidence.didDecodeAnother, !evidence.tried.isEmpty,
              evidence.tried.values.allSatisfy({ $0.isSuperset(of: enabled) }) else { return nil }
        return Proof(.noDecoderForIt(tried: enabled.sorted { $0.rawValue < $1.rawValue }))
    }
}

// MARK: - Verdict

/// Why a video is passed over.
enum Verdict: Equatable, Sendable {
    case proven(Proof)
    /// The app has no way to play it yet. Nothing is said about the video.
    case setAside(Need)

    /// Holds until the app starts again. The others are examined anew when the app returns or the network does.
    var isLasting: Bool {
        switch self {
        case .proven(let proof): return proof.isFromMetadata
        case .setAside(let need): return need != .memory
        }
    }
}
