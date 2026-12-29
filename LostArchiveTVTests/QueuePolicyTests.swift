//
//  QueuePolicyTests.swift
//  LostArchiveTVTests
//
//  The small rules the playback queue is built from.
//

import AVFoundation
import Foundation
import Testing
import VideoToolbox
@testable import LATV

struct SlotReadinessTests {
    typealias Snapshot = SlotReadiness.Snapshot

    @Test(arguments: [
        ("4.4 s clip, fully loaded", Snapshot(status: .readyToPlay, bufferedAhead: 4.4, remaining: 4.4), true),
        ("2 s left, all loaded", Snapshot(status: .readyToPlay, bufferedAhead: 1.6, remaining: 2), true),
        ("likely to keep up with 1 s", Snapshot(status: .readyToPlay, isLikelyToKeepUp: true, bufferedAhead: 1, remaining: 600), true),
        ("buffer full", Snapshot(status: .readyToPlay, isBufferFull: true, bufferedAhead: 1, remaining: 600), true),
        ("3 s of a long video", Snapshot(status: .readyToPlay, bufferedAhead: 3, remaining: 600), true),
        ("2 s of a long video", Snapshot(status: .readyToPlay, bufferedAhead: 2, remaining: 600), false),
        ("unknown length, nothing loaded", Snapshot(status: .readyToPlay), false),
        ("status unknown", Snapshot(status: .unknown, isLikelyToKeepUp: true, bufferedAhead: 60, remaining: 600), false),
        ("failed", Snapshot(status: .failed, isLikelyToKeepUp: true, isBufferFull: true, bufferedAhead: 60, remaining: 60), false),
    ])
    func isReady(name: String, snapshot: Snapshot, expected: Bool) {
        #expect(SlotReadiness.isReady(snapshot) == expected, "\(name)")
    }
}

struct PrimingPolicyTests {
    typealias Snapshot = SlotReadiness.Snapshot

    /// The player's own promise to keep up is no use to the next player.
    @Test(arguments: [
        ("likely to keep up with 1 s", Snapshot(status: .readyToPlay, isLikelyToKeepUp: true, bufferedAhead: 1, remaining: 600), false),
        ("3 s of a long video", Snapshot(status: .readyToPlay, bufferedAhead: 3, remaining: 600), false),
        ("5 s of a long video", Snapshot(status: .readyToPlay, bufferedAhead: 5, remaining: 600), true),
        ("2 s left, all loaded", Snapshot(status: .readyToPlay, bufferedAhead: 1.6, remaining: 2), true),
        ("no picture yet", Snapshot(status: .readyToPlay, bufferedAhead: 9, remaining: 600, lacksPicture: true), false),
    ])
    func isEnoughToPrime(name: String, snapshot: Snapshot, expected: Bool) {
        #expect(SlotReadiness.isEnoughToPrime(snapshot) == expected, "\(name)")
    }
}

struct StartPositionPolicyTests {
    @Test
    func startPosition_neverGetsNearTheEnd() {
        for duration in [51.0, 60, 100, 300, 1800, 7200] {
            for _ in 0..<200 {
                let start = StartPositionPolicy.startPosition(duration: duration, startsAtBeginning: false)
                #expect(start >= 0 && start <= duration - 40)
            }
        }
    }

    @Test
    func startPosition_isZeroForShortUnknownOrByPreference() {
        #expect(StartPositionPolicy.startPosition(duration: 4.4, startsAtBeginning: false) == 0)
        #expect(StartPositionPolicy.startPosition(duration: 45, startsAtBeginning: false) == 0)
        #expect(StartPositionPolicy.startPosition(duration: nil, startsAtBeginning: false) == 0)
        #expect(StartPositionPolicy.startPosition(duration: 3600, startsAtBeginning: true) == 0)
    }

    @Test
    func corrected_startPastTheRealEndBecomesZero() {
        #expect(StartPositionPolicy.corrected(start: 900, actualDuration: 397) == 0)
        #expect(StartPositionPolicy.corrected(start: 396.5, actualDuration: 397) == 0)
        #expect(StartPositionPolicy.corrected(start: 300, actualDuration: 397) == 300)
        #expect(StartPositionPolicy.corrected(start: 300, actualDuration: .nan) == 300)
    }
}

struct PlaybackFailureTests {
    private func avError(_ code: AVError.Code, underlying: NSError? = nil) -> NSError {
        NSError(domain: AVFoundationErrorDomain, code: code.rawValue,
                userInfo: underlying.map { [NSUnderlyingErrorKey: $0] } ?? [:])
    }

    @Test
    func faultsOfTheFile_areToldFromFaultsOfTheServer() {
        #expect(PlaybackFailure(avError(.failedToParse)) == .wrongMethod)
        #expect(PlaybackFailure(avError(.fileFailedToParse)) == .wrongMethod)
        #expect(PlaybackFailure(avError(.unknown, underlying: status(-8969))) == .wrongMethod)
        #expect(PlaybackFailure(avError(.serverIncorrectlyConfigured)) == .badAnswer)
        #expect(PlaybackFailure(avError(.fileFailedToParse, underlying: URLError(.networkConnectionLost) as NSError)) == .offline)
        #expect(PlaybackFailure(avError(.decodeFailed)) == .decodeFailed)
        #expect(PlaybackFailure(avError(.decodeFailed, underlying: status(kVTVideoDecoderBadDataErr))) == .undecodable)
        #expect(PlaybackFailure(avError(.fileFormatNotRecognized)) == .wrongMethod)
        #expect(PlaybackFailure(avError(.unknown, underlying: NSError(domain: "CoreMediaErrorDomain", code: -12938))) == .fileMissing)
        #expect(PlaybackFailure(avError(.serverIncorrectlyConfigured,
                                        underlying: NSError(domain: "CoreMediaErrorDomain", code: -12938))) == .fileMissing)
        #expect(PlaybackFailure(NetworkError.serverError(statusCode: 404, message: "")) == .fileMissing)
        #expect(PlaybackFailure(NetworkError.serverError(statusCode: 403, message: "")) == .refused(403))
        for failure in [PlaybackFailure.undecodable, .decodeFailed, .wrongMethod, .noPicture] { #expect(failure.subject == .method) }
    }

    private func status(_ code: OSStatus) -> NSError { NSError(domain: NSOSStatusErrorDomain, code: Int(code)) }

    /// A phone that runs out of decoders must not cost the user a good video.
    @Test
    func shortagesOfTheDevice_areNotTheVideosFault() {
        let failures = [
            PlaybackFailure(avError(.decoderTemporarilyUnavailable)), PlaybackFailure(avError(.outOfMemory)),
            PlaybackFailure(avError(.mediaServicesWereReset)),
            PlaybackFailure(avError(.decodeFailed, underlying: status(kVTVideoDecoderNotAvailableNowErr))),
            PlaybackFailure(avError(.unknown, underlying: status(kVTAllocationFailedErr))),
        ]
        for failure in failures { #expect(failure == .noResources && failure.subject == .device) }
    }

    @Test
    func networkTrouble_isAlwaysRetried() {
        let failures = [
            PlaybackFailure(URLError(.timedOut)), PlaybackFailure(URLError(.notConnectedToInternet)),
            PlaybackFailure(URLError(.networkConnectionLost)), PlaybackFailure(URLError(.cannotConnectToHost)),
            PlaybackFailure(NetworkError.serverError(statusCode: 503, message: "")), PlaybackFailure(NetworkError.timeout),
            PlaybackFailure(avError(.unknown, underlying: URLError(.networkConnectionLost) as NSError)),
            PlaybackFailure(avError(.mediaServicesWereReset)), PlaybackFailure(nil),
        ]
        for failure in failures { #expect([.trouble, .device].contains(failure.subject), "\(failure)") }
    }
}

struct NetworkConditionsTests {
    @Test
    func lookahead_followsTheKindOfNetwork() {
        #expect(NetworkConditions().lookahead(maximum: 3) == 3)
        #expect(NetworkConditions(isExpensive: true).lookahead(maximum: 3) == 2)
        #expect(NetworkConditions(isConstrained: true).lookahead(maximum: 3) == 1)
        #expect(NetworkConditions(isExpensive: true, isConstrained: true).lookahead(maximum: 3) == 1)
    }

    @Test
    func priming_isLimitedWhereDataCostsMoney() {
        let wifi = NetworkConditions(), cellular = NetworkConditions(isExpensive: true), low = NetworkConditions(isConstrained: true)
        #expect([wifi, cellular, low].map { $0.primed(maximum: 12) } == [12, 8, 0])
        #expect([wifi, cellular, low].map { $0.dwell(2) } == [.infinity, 2, 0])
        #expect([wifi, cellular, low].map { $0.parallel(maximum: 5) } == [5, 4, 1])
    }
}

struct StartPlacesTests {
    /// Playing begins at the keyframe before the chosen place.
    @Test(arguments: [(60.0, 5.0), (90, 10), (120, 10)]) func shortVideo_doesNotStartAtTheSameKeyframeTwiceInARow(seconds: Double, apart: Double) {
        let places = StartPlaces(), latest = StartPositionPolicy.latestStart(duration: seconds)
        var before: Double?, all: [Double] = []
        for _ in 0..<2000 {
            let start = StartPositionPolicy.startPosition(duration: seconds, startsAtBeginning: false, share: places.share(for: "a", seconds: latest))
            if let before { #expect(abs(start - before) >= min(latest * 0.25, 15) - 0.001 && Int(start / apart) != Int(before / apart)) }
            before = start
            all.append(start)
        }
        #expect(all.allSatisfy { $0 >= 0 && $0 <= latest })
        // Still random: every part of the video comes up, and no order repeats
        for part in 0..<5 { #expect(all.filter { Int($0 / latest * 5) == part }.count > 200) }
        #expect(Set(all).count > 1990)
    }

    @Test func otherVideos_doNotCount_andLongOnesAreFreeNearly() {
        // Everything but the 15 seconds around the last start
        #expect(StartPlaces.share(apartFrom: [0.5], seconds: 3000, chance: 0.5) - 0.5 < 0.0051)
        #expect(StartPlaces.share(apartFrom: [], seconds: 20, chance: 0.4) == 0.4)
        // The worst case leaves a little at the ends and between them
        for chance in stride(from: 0.0, to: 1, by: 0.01) {
            let share = StartPlaces.share(apartFrom: [0.4, 0.85, 0.95], seconds: 20, chance: chance)
            #expect((0..<1).contains(share) && abs(share - 0.4) >= 0.25 - 0.001 && abs(share - 0.85) >= 0.2 - 0.001)
        }
    }

    /// Issue #222. The resolver of the app asks for them.
    @Test func resolver_givesTheSameVideoAnotherStartEachTime() async throws {
        let file = ArchiveFile(name: "short.mp4", format: "h.264", size: "1000000", length: "60")
        let metadata = ArchiveMetadata(files: [file], metadata: nil), resolver = VideoResolver(archiveService: ArchiveService(), startsAtBeginning: { false })
        let descriptor = FeedDescriptor(identifier: ArchiveIdentifier(identifier: "start-places-test", collection: "test"))
        var before: Double?
        for _ in 0..<60 {
            let start = try await resolver.resolve(descriptor, in: metadata).video.startPosition
            if let before { #expect(abs(start - before) > 4.99) }
            before = start
        }
    }
}

struct KeptPlacesTests {
    private let pieces = (0..<10).map { (piece: $0, bytes: 10) }

    @Test func lastPlaces_goBeforeTheNearOnes_andTheirNumberIsKnown() {
        var kept = KeptPlaces()
        kept.places = [8, 0, 4]
        let needed = { (place: Double) in Int(place)..<Int(place) + 2 }
        #expect(kept.surplus(of: pieces, most: 100, spared: { _ in false }, needed: needed) == [])
        #expect(kept.surplus(of: pieces, most: 60, spared: { _ in false }, needed: needed) == [2, 3, 6, 7])
        #expect(kept.fitting == nil)
        #expect(kept.surplus(of: pieces, most: 45, spared: { _ in false }, needed: needed) == [2, 3, 6, 7, 4, 5])
        #expect(kept.fitting == 2)
        // What the player on screen needs goes last
        #expect(kept.surplus(of: pieces, most: 45, spared: { (2...3).contains($0) }, needed: needed) == [6, 7, 4, 5, 0, 1])
        #expect(kept.fitting == 1)
        // There is room again
        _ = kept.surplus(of: Array(pieces.prefix(2)), most: 100, spared: { _ in false }, needed: needed)
        #expect(kept.fitting == 2)
    }
}
