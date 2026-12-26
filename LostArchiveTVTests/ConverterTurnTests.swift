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
        try await Task.sleep(for: .milliseconds(50))
        try await turns.run(two, work("two", .milliseconds(10), diary))
        try await first.value

        #expect(diary.all == ["one begins", "one ends", "one rests", "two begins", "two ends"])
    }

    @Test func filmOnScreen_doesNotWait_andTheOtherOneGoesOnLater() async throws {
        let turns = ConverterTurn(), diary = Diary()
        let beside = await film("beside", .neighbour, turns, diary), screen = await film("screen", .current, turns, diary)
        let first = Task { try await turns.run(beside, work("beside", .milliseconds(400), diary)) }
        try await Task.sleep(for: .milliseconds(100))
        try await turns.run(screen, work("screen", .milliseconds(10), diary))
        try await first.value

        #expect(diary.all == ["beside begins", "beside stops", "beside rests", "screen begins", "screen ends",
                              "screen rests", "beside begins", "beside ends"])
    }

    @Test func filmThatComesOnScreen_goesFirst() async throws {
        let turns = ConverterTurn(), diary = Diary()
        let one = await film("one", .neighbour, turns, diary), two = await film("two", .neighbour, turns, diary)
        let first = Task { try await turns.run(one, work("one", .milliseconds(400), diary)) }
        try await Task.sleep(for: .milliseconds(50))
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
        try await Task.sleep(for: .milliseconds(50))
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
        try await Task.sleep(for: .milliseconds(50))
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
        try await Task.sleep(for: .milliseconds(100))
        let first = Task { try await turns.run(one, work("one", .milliseconds(300), diary)) }
        try await Task.sleep(for: .milliseconds(50))
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        try await Task.sleep(for: .milliseconds(500))
        #expect(diary.all == ["one begins", "one stops", "one rests"])

        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        try await first.value
        #expect(diary.all.suffix(2) == ["one begins", "one ends"])
    }
}
