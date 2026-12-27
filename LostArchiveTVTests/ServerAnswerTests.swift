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
        #expect(failure == .server(status) && failure.subject == .trouble)
    }

    /// Said by one server, once. What it takes to be proof is in `ProofTests`.
    @Test(arguments: [(401, PlaybackFailure.refused(401)), (403, .refused(403)), (404, .fileMissing), (410, .fileMissing)])
    func missingVideo_isAskedForElsewhere(status: Int, expected: PlaybackFailure) {
        let failure = PlaybackFailure(NetworkError.serverError(statusCode: status, message: ""))
        #expect(failure == expected && failure.subject == .absence)
    }
}
