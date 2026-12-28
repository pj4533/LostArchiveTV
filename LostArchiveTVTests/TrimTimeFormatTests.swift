//
//  TrimTimeFormatTests.swift
//  LostArchiveTVTests
//

import Testing
@testable import LATV

struct TrimTimeFormatTests {
    @Test(arguments: [
        (723.0, 1.0, false, "12:03"), (723.46, 0.1, false, "12:03.4"), (723.37, 0.01, false, "12:03.37"), (4323.37, 0.01, true, "1:12:03.37"),
        (3, 1, true, "0:00:03"), (37.28, 0.1, false, "0:37.2"), (0.29, 0.01, false, "0:00.29"), (59.999, 0.01, false, "0:59.99"),
        (.nan, 0.1, false, "0:00.0"), (-3, 1, false, "0:00"), (.infinity, 1, false, "0:00"),
    ])
    func times_areAsExactAsTheZoom(seconds: Double, step: Double, hours: Bool, text: String) {
        #expect(TrimTimeFormat.string(seconds, step: step, hours: hours) == text)
    }

    @Test
    func step_followsTheZoom() {
        #expect([32, 1, 0.99, 0.1, 0.09, 0.017].map { TrimTimeFormat.step(secondsPerPoint: $0) } == [1, 1, 0.1, 0.1, 0.01, 0.01])
    }

    @Test
    func words_haveTenthsOnlyWhenThereAreSome() {
        #expect(TrimTimeFormat.words(62) == "1 minute, 2 seconds")
        #expect(TrimTimeFormat.words(62.34).contains("2.3"))
    }
}
