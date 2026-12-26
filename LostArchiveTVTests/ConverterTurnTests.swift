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
