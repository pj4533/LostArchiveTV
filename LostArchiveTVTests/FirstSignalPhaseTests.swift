import Testing
@testable import LATV

struct FirstSignalPhaseTests {
    @Test func searchRestartsTheRevealAndClearingStopsIt() {
        var phase = FirstSignalPhase.finished
        phase.searchChanged(active: true, ready: false, hasPicture: false)
        #expect(phase == .waiting)
        phase.update(ready: true, hasPicture: true)
        #expect(phase == .revealing)
        phase.searchChanged(active: true, ready: true, hasPicture: false)
        #expect(phase == .waiting)
        phase.searchChanged(active: false, ready: false, hasPicture: false)
        #expect(phase == .finished)
        phase.searchChanged(active: true, ready: true, hasPicture: true)
        #expect(phase == .revealing)
    }

    @Test func everyDesignCanBeReplacedWithoutAnImmediateRepeat() {
        #expect(SignalTheme.allCases.count == 6)
        for previous in SignalTheme.allCases {
            #expect(SignalTheme.pick(excluding: previous) != previous)
        }
    }

    @Test func requiresAnActualPictureAtThePlaybackTarget() {
        var phase = FirstSignalPhase.waiting
        phase.update(ready: true, hasPicture: false)
        #expect(phase == .waiting)
        phase.update(ready: false, hasPicture: true)
        #expect(phase == .waiting)
        phase.update(ready: true, hasPicture: true)
        #expect(phase == .revealing)
        #expect(phase.isVisible(hasError: false))
    }

    @Test func errorsTakePriorityAndRetryCanStillReveal() {
        var phase = FirstSignalPhase.waiting
        #expect(!phase.isVisible(hasError: true))
        #expect(phase.isVisible(hasError: false))
        phase.update(ready: true, hasPicture: true)
        #expect(!phase.isVisible(hasError: true))
        #expect(phase == .revealing)
    }

    @Test func laterPlayerChangesNeverRestartTheLaunch() {
        var phase = FirstSignalPhase.revealing
        phase.update(ready: false, hasPicture: false)
        #expect(phase == .revealing)
        phase = .finished
        phase.update(ready: false, hasPicture: false)
        phase.update(ready: true, hasPicture: true)
        #expect(phase == .finished)
        #expect(!phase.isVisible(hasError: false))
    }
}
