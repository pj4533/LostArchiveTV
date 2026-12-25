//
//  PlayerLayoutTests.swift
//  LostArchiveTVTests
//

import SwiftUI
import Testing
@testable import LATV

/// Issue #167: on its side, a phone showed the video 116 points high.
struct PlayerLayoutTests {
    /// Pages of an iPhone SE, 18 Pro and 18 Pro Max on their sides, without the safe areas.
    @Test(arguments: [CGSize(width: 667, height: 326), CGSize(width: 750, height: 338), CGSize(width: 832, height: 376)], [false, true])
    func sideways_theVideoGetsTheRoom(page: CGSize, hasBackButton: Bool) {
        let frame = PlayerLayout.videoFrame(in: page, isWide: true, hasBackButton: hasBackButton)
        let film = min(frame.height, frame.width * 3 / 4)
        #expect(film > page.height * 0.8)
        #expect(frame.maxX <= page.width - PlayerLayout.panelWidth, "clear of the details")
        #expect(frame.minX >= (hasBackButton ? PlayerLayout.backButtonWidth : 0))
        #expect(page.height >= 7 * 44, "all buttons fit")
    }

    @Test
    func upright_theVideoStaysWhereItWas() {
        let frame = PlayerLayout.videoFrame(in: CGSize(width: 402, height: 729), isWide: false, hasBackButton: true)
        #expect(frame == CGRect(x: 0, y: 93.5, width: 402, height: 402))
        // Too low for any video, but never less than nothing
        #expect(PlayerLayout.videoFrame(in: CGSize(width: 100, height: 100), isWide: false, hasBackButton: false).height == 0)
        #expect(PlayerLayout.videoFrame(in: CGSize(width: 100, height: 100), isWide: true, hasBackButton: true).width == 0)
    }

    @Test
    func onlyALowScreen_isWide() {
        #expect(PlayerLayout.isWide(.compact) && !PlayerLayout.isWide(.regular) && !PlayerLayout.isWide(nil))
    }
}
