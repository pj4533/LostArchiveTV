//
//  PlayerUIStateTests.swift
//  LostArchiveTVTests
//

import CoreGraphics
import Testing
@testable import LATV

/// Issue #212: one tap hides the whole UI of the player, and another brings it back.
@MainActor
struct PlayerUIStateTests {
    @Test
    func upright_nothingHides() {
        let ui = PlayerUIState()
        ui.toggle()
        #expect(!ui.isHidden)
    }

    @Test
    func sideways_everyTapChangesIt() {
        let ui = PlayerUIState()
        ui.canHide = true
        #expect(!ui.isHidden, "shown after a turn")
        ui.toggle()
        #expect(ui.isHidden)
        ui.toggle()
        #expect(!ui.isHidden)
    }

    /// Upright again, or VoiceOver was switched on.
    @Test
    func whenItMustNotHide_itComesBackAndStays() {
        let ui = PlayerUIState()
        ui.canHide = true
        ui.toggle()
        ui.canHide = false
        #expect(!ui.isHidden)
        ui.canHide = true
        #expect(!ui.isHidden, "the last tap is forgotten")
    }

    @Test
    func whoCouldNotFindIt_keepsIt() {
        #expect(PlayerUIState.canHide(isWide: true, isVoiceOverOn: false, isSwitchControlOn: false))
        #expect(!PlayerUIState.canHide(isWide: false, isVoiceOverOn: false, isSwitchControlOn: false))
        #expect(!PlayerUIState.canHide(isWide: true, isVoiceOverOn: true, isSwitchControlOn: false))
        #expect(!PlayerUIState.canHide(isWide: true, isVoiceOverOn: false, isSwitchControlOn: true))
    }

    @Test
    func show_bringsItBack() {
        let ui = PlayerUIState()
        ui.canHide = true
        ui.toggle()
        ui.show()
        #expect(!ui.isHidden && ui.canHide)
    }

    @Test
    func turn_ends() async {
        let ui = PlayerUIState()
        ui.beginTurn()
        ui.beginTurn()
        #expect(ui.isTurning)
        await eventually("there again") { !ui.isTurning }
    }

    // MARK: - The time line

    @Test
    func fingerAlongTheTimeLine_isFollowed() {
        var drag = TimeLineDrag().moved(to: 0.5, by: .zero)
        #expect(drag.fraction == 0.5, "a tap counts")
        drag = drag.moved(to: 0.6, by: CGSize(width: 20, height: 5))
        // Once it is known, the finger may leave the line
        drag = drag.moved(to: 0.7, by: CGSize(width: 40, height: 90))
        #expect(drag.fraction == 0.7)
        #expect(drag.moved(to: 1.4, by: CGSize(width: 300, height: 90)).fraction == 1)
    }

    @Test
    func swipeFromTheTimeLine_movesNothing() {
        let drag = TimeLineDrag().moved(to: 0.5, by: .zero).moved(to: 0.5, by: CGSize(width: 2, height: -12))
        #expect(drag.fraction == nil)
        #expect(drag.moved(to: 0.9, by: CGSize(width: 100, height: -40)).fraction == nil)
    }
}
