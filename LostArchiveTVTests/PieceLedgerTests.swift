import AVFoundation
import Foundation
import Testing
@testable import LATV

/// What the notes about pieces say about a film. Pieces of two seconds.
struct PieceLedgerTests {
    private static func ledger(_ pieces: Int = 6, built: [Int] = [], asked: [Int] = []) -> PieceLedger {
        let ledger = PieceLedger()
        ledger.open(seconds: Array(repeating: 2, count: pieces))
        built.forEach(ledger.built)
        asked.forEach({ ledger.ask($0) })
        return ledger
    }

    private static func snapshot(_ status: AVPlayerItem.Status = .readyToPlay, lacksPicture: Bool = false) -> SlotReadiness.Snapshot {
        // What a player says while the server in the app answers at once
        SlotReadiness.Snapshot(status: status, isLikelyToKeepUp: true, isBufferFull: true, bufferedAhead: 100, lacksPicture: lacksPicture)
    }

    @Test func filmThatIsNotOpen_isAwaited() {
        let stretch = PieceLedger().stretch(from: 0)
        #expect(stretch.isAwaited)
        #expect(!stretch.isEnough)
    }

    @Test func onlyPiecesWithoutAGap_count() {
        let ledger = Self.ledger(built: [1, 2, 4], asked: [3])
        #expect(ledger.stretch(from: 0) == .init())
        #expect(ledger.stretch(from: 2.5) == .init(seconds: 3.5, pieces: 2, isAwaited: true))
        #expect(ledger.stretch(from: 8) == .init(seconds: 2, pieces: 1))
        // Asking for a piece that is there changes nothing
        ledger.ask(2)
        ledger.built(3)
        #expect(ledger.stretch(from: 2.5) == .init(seconds: 7.5, pieces: 4))
    }

    @Test func droppedPiece_isMissing_andCanBeAskedForAgain() {
        let ledger = Self.ledger(built: [0, 1, 2], asked: [3])
        ledger.dropped(1)
        ledger.dropped(3)
        ledger.dropped(99)
        #expect(ledger.stretch(from: 0) == .init(seconds: 2, pieces: 1), "Missing, and nobody waits for it yet")
        #expect(ledger.stretch(from: 6).isAwaited, "One that was asked for stays so")
        ledger.ask(1)
        #expect(ledger.stretch(from: 0) == .init(seconds: 2, pieces: 1, isAwaited: true))
    }

    /// Nothing will come for a piece that cannot be made, so nobody may wait for it.
    @Test func pieceThatCannotBeMade_isNotAwaited() {
        let ledger = Self.ledger(built: [0], asked: [1])
        ledger.failed(1, CancellationError())
        #expect(ledger.stretch(from: 0).isAwaited, "Interrupted is not failed")
        ledger.failed(1, MP4Error.damaged("a test"))
        #expect(ledger.stretch(from: 0) == .init(seconds: 2, pieces: 1, failure: .wrongMethod))
        #expect(ledger.stretch(from: 2.5) == .init(failure: .wrongMethod))
        // The player asks once more
        ledger.ask(1)
        #expect(ledger.stretch(from: 0).failure == .wrongMethod)
        ledger.ask(1, again: true)
        #expect(ledger.stretch(from: 0) == .init(seconds: 2, pieces: 1, isAwaited: true))
        ledger.failed(1, RangeStoreError.changed(size: 1))
        ledger.built(1)
        #expect(ledger.stretch(from: 0).failure == nil && ledger.stretch(from: 0).pieces == 2)
        // One that was made does not become a failure
        ledger.failed(1, MP4Error.damaged("a test"))
        #expect(ledger.stretch(from: 0).pieces == 2)
    }

    @Test func enough_isTwoPiecesAndThreeSeconds_orAllThereIs() {
        #expect(!Self.ledger(built: [0]).stretch(from: 0).isEnough)
        #expect(Self.ledger(built: [0, 1]).stretch(from: 0).isEnough)
        #expect(!Self.ledger(built: [0, 1]).stretch(from: 1.5).isEnough, "2.5 seconds are left of them")
        #expect(Self.ledger(built: [5]).stretch(from: 10.5).isEnough)
        #expect(Self.ledger(built: [5]).stretch(from: 13).isEnough, "Behind the end")
        #expect(!Self.ledger(built: [4]).stretch(from: 8).isEnough)

        let long = PieceLedger()
        long.open(seconds: [10, 10])
        long.built(0)
        #expect(!long.stretch(from: 0).isEnough, "AVPlayer wants two pieces, however long they are")
    }

    @Test func playersPromise_isWorthNothing() {
        let one = Self.ledger(built: [0]).stretch(from: 0), two = Self.ledger(built: [0, 1]).stretch(from: 0)
        #expect(SlotReadiness.isReady(Self.snapshot()), "The rule for other videos")
        #expect(!SlotReadiness.isReady(Self.snapshot(), stored: one))
        #expect(SlotReadiness.isReady(Self.snapshot(), stored: two))
        #expect(!SlotReadiness.isReady(Self.snapshot(.unknown), stored: two))
        #expect(!SlotReadiness.isReady(Self.snapshot(lacksPicture: true), stored: two))
    }

    @Test func playlist_namesEveryPieceAndTheEnd() {
        let text = FragmentPlaylist.text(seconds: [2, 2.5, 0.123456])
        #expect(text == """
            #EXTM3U
            #EXT-X-VERSION:7
            #EXT-X-TARGETDURATION:3
            #EXT-X-PLAYLIST-TYPE:VOD
            #EXT-X-INDEPENDENT-SEGMENTS
            #EXT-X-MAP:URI="init.mp4"
            #EXTINF:2.00000,
            0.m4s
            #EXTINF:2.50000,
            1.m4s
            #EXTINF:0.12346,
            2.m4s
            #EXT-X-ENDLIST

            """)
        #expect(FragmentPlaylist.piece(named: "12.m4s") == 12)
        for name in ["-1.m4s", "01.m4s", "x.m4s", "1.ts", "init.mp4", "+1.m4s"] { #expect(FragmentPlaylist.piece(named: name) == nil) }
    }
}
