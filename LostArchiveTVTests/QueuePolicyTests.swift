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
