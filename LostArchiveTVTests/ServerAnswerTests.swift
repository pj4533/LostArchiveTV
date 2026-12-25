//
//  ServerAnswerTests.swift
//  LostArchiveTVTests
//

import Testing
@testable import LATV

/// Issues #93 and #165: an HTTP error is what it is, and never an unreadable video.
struct ServerAnswerTests {
    @Test(arguments: [429, 500, 502, 503])
    func busyServer_isAskedAgainLater(status: Int) {
        let failure = PlaybackFailure(NetworkError.serverError(statusCode: status, message: ""))
        #expect(failure == .server(status) && failure.recovery == .retry)
    }

    @Test(arguments: [(403, PlaybackFailure.itemUnavailable), (404, .fileMissing), (410, .fileMissing)])
    func missingVideo_isPassedOver(status: Int, expected: PlaybackFailure) {
        let failure = PlaybackFailure(NetworkError.serverError(statusCode: status, message: ""))
        #expect(failure == expected && failure.recovery == .skip)
    }
}
