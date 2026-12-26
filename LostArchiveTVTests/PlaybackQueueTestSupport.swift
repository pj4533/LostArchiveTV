//
//  PlaybackQueueTestSupport.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

/// Holds every suite that uses real players. They run one after another, so that they do not slow each other down.
@Suite(.serialized)
enum QueueSuites {}

/// Waits for something that happens on its own. Fails the test when it does not happen.
@MainActor
func eventually(_ what: Comment, within seconds: Double = 15, sourceLocation: SourceLocation = #_sourceLocation,
                _ condition: @MainActor () -> Bool) async {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition(), what, sourceLocation: sourceLocation)
}

/// Checks that something stays true for a while.
@MainActor
func always(_ what: Comment, for seconds: Double, sourceLocation: SourceLocation = #_sourceLocation,
            _ condition: @MainActor () -> Bool) async {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        guard condition() else {
            Issue.record(what, sourceLocation: sourceLocation)
            return
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

/// How each entry of a test feed behaves. Entries that are not listed play a good file.
actor Library {
    enum Entry {
        case plays([URL])
        /// The same with a length in the metadata.
        case film(URL, seconds: Double)
        /// The first lookup gives one address, and later ones another.
        case moves(from: URL, to: URL)
        /// Played from the item's own server first, with the permanent address as the fallback.
        case direct(URL, fallback: URL)
        /// Held by several servers.
        case mirrored([URL], fallback: URL)
        case fails(PlaybackFailure)
        /// Every lookup takes this many seconds and then fails.
        case failsLate(PlaybackFailure, seconds: Double)
        case never
    }

    let good: URL
    private var entries: [String: Entry]
    private(set) var lookups: [FeedDescriptor] = []
    var startPosition = 0.0

    init(good: URL, _ entries: [String: Entry] = [:], startPosition: Double = 0) {
        self.good = good
        self.entries = entries
        self.startPosition = startPosition
    }

    func set(_ id: String, _ entry: Entry) { entries[id] = entry }
    func lookupCount(_ id: String) -> Int { lookups.filter { $0.identifier.identifier == id }.count }

    func resolve(_ descriptor: FeedDescriptor) async throws -> ResolvedVideo {
        lookups.append(descriptor)
        switch entries[descriptor.identifier.identifier] ?? .plays([good]) {
        case .plays(let urls): return Self.video(descriptor.identifier, urls, startPosition: startPosition)
        case .film(let url, let seconds):
            // Straight from a server, as most videos are
            let plain = Self.video(descriptor.identifier, [url], startPosition: startPosition, length: "\(seconds)")
            let permanent = url.deletingLastPathComponent().appendingPathComponent("permanent.mp4")
            return ResolvedVideo(video: plain.video, sources: plain.sources.map {
                PlaybackSource(file: $0.file, playURL: $0.playURL, downloadURL: permanent)
            })
        case .moves(let old, let new):
            let isFirst = lookupCount(descriptor.identifier.identifier) == 1
            return Self.video(descriptor.identifier, [isFirst ? old : new], startPosition: startPosition)
        case .direct(let own, let fallback):
            let sources = [own, fallback].map { url in
                PlaybackSource(file: ArchiveFile(name: "a.mp4", format: "h.264", size: nil, length: nil),
                               playURL: url, downloadURL: fallback)
            }
            let video = Self.video(descriptor.identifier, [own], startPosition: startPosition).video
            return ResolvedVideo(video: video, sources: sources, stillFrames: [])
        case .mirrored(let servers, let fallback):
            let file = ArchiveFile(name: "a.mp4", format: "h.264", size: nil, length: nil)
            let sources = (servers + [fallback]).map { PlaybackSource(file: file, playURL: $0, downloadURL: fallback) }
            return ResolvedVideo(video: Self.video(descriptor.identifier, [servers[0]], startPosition: startPosition).video,
                                 sources: sources, stillFrames: [])
        case .fails(let failure): throw failure
        case .failsLate(let failure, let seconds):
            try await Task.sleep(for: .seconds(seconds))
            throw failure
        case .never:
            // Ignores cancellation, like a request that hangs
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + 60) { continuation.resume() }
            }
            throw PlaybackFailure.timedOut
        }
    }

    private static func video(_ identifier: ArchiveIdentifier, _ urls: [URL], startPosition: Double,
                              length: String? = nil) -> ResolvedVideo {
        let sources = urls.map { url in
            PlaybackSource(file: ArchiveFile(name: url.path, format: "h.264", size: nil, length: length),
                           playURL: url, downloadURL: url)
        }
        return ResolvedVideo(
            video: CachedVideo(identifier: identifier.identifier, collection: identifier.collection,
                               metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: sources[0].file,
                               videoURL: urls[0], asset: AVURLAsset(url: urls[0]), startPosition: startPosition,
                               addedToFavoritesAt: nil, totalFiles: 1),
            sources: sources, stillFrames: [])
    }
}

extension PlaybackQueue.Configuration {
    /// The real rules with short waits.
    static var quick: Self {
        var configuration = Self()
        configuration.slowAfter = 0.6
        configuration.stallDeadline = 1
        configuration.lookupDeadline = 1
        configuration.suspendedAfter = 0.2
        configuration.backoff = [0.1, 0.2, 0.3]
        configuration.proof.gap = 0.5
        configuration.inspector = .isolated()
        configuration.tick = 0.05
        // The tests run one after another in the same app, which grows
        configuration.footprintLimit = .max
        // What these tests were written for. `MemoryBudgetTests` cover the amount that follows the device.
        configuration.mostBytes = 165_000_000
        return configuration
    }
}

extension ItemInspector {
    /// Asks real servers in the real way, and shares nothing with other tests. A refusal in one test would count in the next.
    static func isolated(askAboutAnother: @escaping @Sendable (ControlRecord) -> Void = { _ in }) -> ItemInspector {
        let record = ControlRecord()
        return ItemInspector(store: RangeStore(throttle: ArchiveThrottle(), disk: nil), record: record, askAboutAnother: { _ in askAboutAnother(record) })
    }
}

extension QueueSlot {
    /// Why it was proven unplayable.
    var proven: Proof.Reason? { if case .unavailable(let proof) = state { return proof.reason } else { return nil } }
    var isSetAside: Bool { if case .setAside = state { return true } else { return false } }
}

@MainActor
func identifiers(_ names: [String]) -> [ArchiveIdentifier] {
    names.map { ArchiveIdentifier(identifier: $0, collection: "test") }
}

/// A home feed that offers v0, v1, v2 ... in that order.
@MainActor
func countingSource(first names: [String] = []) -> RandomFeedSource {
    let counter = Counter(names)
    return RandomFeedSource(retryDelay: 0.05) { count, _, _ in await counter.take(count) }
}

actor Counter {
    private var count = 0
    private var names: [String]
    init(_ names: [String]) { self.names = names }
    func take(_ number: Int) -> [ArchiveIdentifier] {
        (0..<number).map { _ in
            defer { count += 1 }
            return ArchiveIdentifier(identifier: count < names.count ? names[count] : "v\(count)", collection: "test")
        }
    }
}

@MainActor
func makeQueue(_ source: FeedSource, _ library: Library, _ configuration: PlaybackQueue.Configuration = .quick,
               connectivity: AsyncStream<NetworkConditions>? = nil) -> PlaybackQueue {
    PlaybackQueue(source: source, configuration: configuration,
                  connectivity: connectivity ?? AsyncStream { $0.yield(NetworkConditions()) },
                  resolve: { try await library.resolve($0) })
}

@MainActor
extension PlaybackQueue {
    var livePlayers: Int { allSlots.filter { $0.player != nil }.count }
    /// Without the ones that only load the first seconds of videos further away. There are never many of those.
    var keptPlayers: Int {
        #expect(livePlayers <= configuration.mostPlayers)
        return allSlots.filter { $0.player != nil && ($0 === current || liveIDs.contains($0.id)) }.count
    }
    var isPlayingCurrent: Bool { (current?.player?.rate ?? 0) > 0 }

    func readyAhead(_ count: Int) -> Bool { ahead.count >= count && ahead.prefix(count).allSatisfy(\.isReady) }
    func readyBehind(_ count: Int) -> Bool { behind.count >= count && behind.suffix(count).allSatisfy(\.isReady) }
}

/// Measures the longest time the main thread was too busy to answer. A swipe would have been stuck that long.
final class MainThreadWatch: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MainThreadWatch")
    private var isRunning = true
    private var longest = 0.0

    init() { check() }

    func stop() -> Double {
        queue.sync {
            isRunning = false
            return longest
        }
    }

    private func check() {
        let asked = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async { [self] in
            let waited = ProcessInfo.processInfo.systemUptime - asked
            queue.asyncAfter(deadline: .now() + 0.02) { [self] in
                longest = max(longest, waited)
                if waited > 0.5 { print("MAIN THREAD HELD \(waited) s") }
                if isRunning { check() }
            }
        }
    }
}
