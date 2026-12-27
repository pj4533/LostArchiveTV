import Foundation
import os
import Testing
import UIKit
@testable import LATV

@Suite(.timeLimit(.minutes(1)))
struct ConverterTurnTests {
    /// Writes down what happens.
    private final class Diary: Sendable {
        private let lines = OSAllocatedUnfairLock(initialState: [String]())
        func write(_ line: String) { lines.withLock { $0.append(line) } }
        var all: [String] { lines.withLock { $0 } }

        /// Waits for a line, however busy the machine is.
        func wait(for line: String) async throws {
            let end = ContinuousClock.now + .seconds(20)
            while !all.contains(line) {
                try #require(ContinuousClock.now < end, "Never: \(line). \(all)")
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    private func film(_ name: String, _ priority: StorePriority, _ turns: ConverterTurn, _ diary: Diary) async -> ConverterTurn.Film {
        let film = ConverterTurn.Film { diary.write("\(name) rests") }
        await turns.setPriority(priority, of: film)
        return film
    }

    private func work(_ name: String, _ duration: Duration, _ diary: Diary) -> @Sendable () async throws -> Void {
        {
            diary.write("\(name) begins")
            do { try await Task.sleep(for: duration) } catch {
                diary.write("\(name) stops")
                throw error
            }
            diary.write("\(name) ends")
        }
    }

    @Test func equals_goOneAfterTheOther_andTheLastOneRests() async throws {
        let turns = ConverterTurn(), diary = Diary()
        let one = await film("one", .neighbour, turns, diary), two = await film("two", .neighbour, turns, diary)
        let first = Task { try await turns.run(one, work("one", .milliseconds(200), diary)) }
        try await diary.wait(for: "one begins")
        try await turns.run(two, work("two", .milliseconds(10), diary))
        try await first.value

        #expect(diary.all == ["one begins", "one ends", "one rests", "two begins", "two ends"])
    }

    /// Preparing a film takes a turn for its header and one for each of its first pieces. Between them another film must not get the
    /// turn only because it has waited longer: the first one would rest, and build its decoder and encoder three times.
    @Test func filmThatAsksAgainAtOnce_keepsTheTurn_andRestsOnce() async throws {
        let turns = ConverterTurn(), diary = Diary()
        let one = await film("one", .stock, turns, diary), two = await film("two", .stock, turns, diary)
        let first = Task {
            for part in 1...3 { try await turns.run(one, work("one \(part)", .milliseconds(40), diary)) }
        }
        try await diary.wait(for: "one 1 begins")
        try await turns.run(two, work("two", .milliseconds(10), diary))
        try await first.value

        #expect(diary.all == ["one 1 begins", "one 1 ends", "one 2 begins", "one 2 ends", "one 3 begins", "one 3 ends", "one rests", "two begins", "two ends"])
    }

    /// Not without end. The limit is long against one piece and short against all of them, so that a busy machine, on which a piece
    /// of 20 ms can take several times as long, changes nothing.
    @Test func filmThatKeepsAsking_letsItsEqualsGoAfterAWhile() async throws {
        let turns = ConverterTurn(keeps: (.milliseconds(500), .seconds(1))), diary = Diary()
        let one = await film("one", .neighbour, turns, diary), two = await film("two", .neighbour, turns, diary)
        let first = Task {
            for part in 1...80 { try await turns.run(one, work("one \(part)", .milliseconds(20), diary)) }
        }
        try await diary.wait(for: "one 1 begins")
        try await turns.run(two, work("two", .milliseconds(10), diary))
        let before = diary.all
        try await first.value

        #expect(before.contains("one 2 ends") && !before.contains("one 80 begins"), "\(before)")
        #expect(diary.all.filter { $0 == "one rests" }.count == 1 && diary.all.last == "one 80 ends")
    }

    /// The film on screen and the one that is saved from the trim screen are of one rank, and neither may wait for the other's
    /// hundreds of pieces.
    @Test func filmsOfTheScreen_takeTurnsPieceByPiece() async throws {
        let turns = ConverterTurn(), diary = Diary()
        let clip = await film("clip", .current, turns, diary), screen = await film("screen", .current, turns, diary)
        let first = Task {
            for part in 1...3 { try await turns.run(clip, work("clip \(part)", .milliseconds(40), diary)) }
        }
        try await diary.wait(for: "clip 1 begins")
        try await turns.run(screen, work("screen", .milliseconds(10), diary))
        try await first.value

        #expect(Array(diary.all.prefix(4)) == ["clip 1 begins", "clip 1 ends", "clip rests", "screen begins"], "\(diary.all)")
    }

    /// And never before a film that matters more.
    @Test func filmOnScreen_goesBeforeOneThatKeepsTheTurn() async throws {
        let turns = ConverterTurn(keeps: (.seconds(2), .seconds(10))), diary = Diary()
        let stock = await film("stock", .stock, turns, diary), screen = await film("screen", .current, turns, diary)
        try await turns.run(stock, work("stock", .milliseconds(10), diary))
        let began = ContinuousClock.now
        try await turns.run(screen, work("screen", .milliseconds(10), diary))

        #expect(ContinuousClock.now - began < .seconds(1), "It waited for a film in the stock that might have asked again")
        #expect(diary.all == ["stock begins", "stock ends", "stock rests", "screen begins", "screen ends"])
    }

    @Test func filmOnScreen_doesNotWait_andTheOtherOneGoesOnLater() async throws {
        let turns = ConverterTurn(), diary = Diary()
        let beside = await film("beside", .neighbour, turns, diary), screen = await film("screen", .current, turns, diary)
        let first = Task { try await turns.run(beside, work("beside", .seconds(1), diary)) }
        try await diary.wait(for: "beside begins")
        try await turns.run(screen, work("screen", .milliseconds(10), diary))
        try await first.value

        #expect(diary.all == ["beside begins", "beside stops", "beside rests", "screen begins", "screen ends",
                              "screen rests", "beside begins", "beside ends"])
    }

    @Test func filmThatComesOnScreen_goesFirst() async throws {
        let turns = ConverterTurn(), diary = Diary()
        let one = await film("one", .neighbour, turns, diary), two = await film("two", .neighbour, turns, diary)
        let first = Task { try await turns.run(one, work("one", .seconds(1), diary)) }
        try await diary.wait(for: "one begins")
        let second = Task { try await turns.run(two, work("two", .milliseconds(10), diary)) }
        try await Task.sleep(for: .milliseconds(50))
        await turns.setPriority(.current, of: two)
        try await second.value
        try await first.value

        #expect(diary.all.prefix(5) == ["one begins", "one stops", "one rests", "two begins", "two ends"])
    }

    /// Its bytes may never come. But one that only needs long must be finished some time.
    @Test func filmThatTakesLong_letsOthersGoFirst_andIsFinishedAllTheSame() async throws {
        let turns = ConverterTurn(patience: .milliseconds(200)), diary = Diary()
        let slow = await film("slow", .neighbour, turns, diary), quick = await film("quick", .neighbour, turns, diary)
        let first = Task { try await turns.run(slow, work("slow", .milliseconds(700), diary)) }
        try await diary.wait(for: "slow begins")
        let others = Task {
            while !Task.isCancelled { try await turns.run(quick, work("quick", .milliseconds(20), diary)) }
        }
        try await first.value
        others.cancel()

        let all = diary.all
        #expect(try #require(all.firstIndex(of: "quick ends")) < (try #require(all.firstIndex(of: "slow ends"))))
        #expect(all.filter { $0 == "slow stops" }.count == 2)
    }

    @Test func whoGivesUp_isNotWaitedFor() async throws {
        let turns = ConverterTurn(), diary = Diary()
        let one = await film("one", .neighbour, turns, diary), two = await film("two", .neighbour, turns, diary)
        let first = Task { try await turns.run(one, work("one", .seconds(30), diary)) }
        try await diary.wait(for: "one begins")
        let second = Task { try await turns.run(two, work("two", .seconds(30), diary)) }
        try await Task.sleep(for: .milliseconds(50))
        second.cancel()
        await #expect(throws: CancellationError.self) { try await second.value }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }

        try await turns.run(two, work("two", .milliseconds(1), diary))
        #expect(diary.all.last == "two ends")
    }

    @Test func nobodyConverts_whileTheAppIsAway() async throws {
        let center = NotificationCenter(), turns = ConverterTurn(center: center), diary = Diary()
        let one = await film("one", .current, turns, diary)
        let first = Task { try await turns.run(one, work("one", .seconds(1), diary)) }
        try await diary.wait(for: "one begins")
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        try await diary.wait(for: "one rests")
        try await Task.sleep(for: .milliseconds(300))
        #expect(diary.all == ["one begins", "one stops", "one rests"])

        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        try await first.value
        #expect(diary.all.suffix(2) == ["one begins", "one ends"])
    }

    /// The app comes back while a film still lets go of its decoder, and another one gets the turn. That one must rest as well
    /// when a third one comes, or two films hold a decoder and an encoder.
    @Test func filmThatRestsSlowly_doesNotMakeTheNextOneForgotten() async throws {
        let center = NotificationCenter(), turns = ConverterTurn(center: center), diary = Diary()
        let slow = ConverterTurn.Film(priority: .neighbour) {
            // Only the first time: the next film asks as well, and the answers can come in any order
            let isFirst = !diary.all.contains("slow rests")
            diary.write("slow rests")
            // In a task of its own, which nobody cancels
            if isFirst { try? await Task { try await diary.wait(for: "next begins") }.value }
            diary.write("slow has rested")
        }
        let next = await film("next", .neighbour, turns, diary), third = await film("third", .neighbour, turns, diary)
        let first = Task { try await turns.run(slow, work("slow", .seconds(30), diary)) }
        try await diary.wait(for: "slow begins")
        let second = Task { try await turns.run(next, work("next", .milliseconds(500), diary)) }
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        try await diary.wait(for: "slow rests")
        first.cancel()
        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        try await second.value
        #expect(diary.all.filter { $0 == "slow has rested" }.count == 2)

        try await turns.run(third, work("third", .milliseconds(1), diary))

        #expect(diary.all.suffix(4) == ["next ends", "next rests", "third begins", "third ends"], "\(diary.all)")
    }

    /// Each time both notes come at once, also before anybody could have listened.
    @Test func appThatComesBackAtOnce_goesOnConverting() async throws {
        for _ in 0..<200 {
            let center = NotificationCenter(), turns = ConverterTurn(center: center), diary = Diary()
            center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            let one = await film("one", .current, turns, diary)
            let task = Task { try await turns.run(one, work("one", .milliseconds(1), diary)) }
            try await diary.wait(for: "one ends")
            try await task.value
        }
    }
}
