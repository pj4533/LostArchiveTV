import Foundation
import os
import Testing
@testable import LATV

@Suite(.timeLimit(.minutes(1)))
struct ArchiveThrottleTests {
    /// A clock that the test moves.
    private final class Clock: Sendable {
        private let time = OSAllocatedUnfairLock(initialState: 1000.0)
        var now: Double { time.withLock { $0 } }
        func pass(_ seconds: Double) { time.withLock { $0 += seconds } }
    }

    private static func throttle(_ clock: Clock, _ limits: ArchiveThrottle.Limits = .init()) -> ArchiveThrottle {
        ArchiveThrottle(limits: limits, now: { clock.now })
    }

    @Test func limits_followTheNetwork() {
        #expect(ArchiveThrottle.Limits(NetworkConditions()) == .init(perHost: 4, total: 6))
        #expect(ArchiveThrottle.Limits(NetworkConditions(isExpensive: true)) == .init(perHost: 2, total: 2))
        #expect(ArchiveThrottle.Limits(NetworkConditions(isExpensive: true, isConstrained: true)) == .init(perHost: 1, total: 1))
    }

    /// Small reads would rather ask another server.
    @Test func pauseWhileSomebodyImpatientWaits_sendsThemAway() async throws {
        let clock = Clock(), throttle = Self.throttle(clock, .init(perHost: 1, total: 6))
        try await throttle.enter(UUID(), host: "a", priority: .current)
        let waiting = Task { try await throttle.enter(UUID(), host: "a", priority: .stock, isPatient: false) }
        try await Task.sleep(for: .milliseconds(100))
        await throttle.note(status: 503, host: "a", item: "one", retryAfter: 60, began: clock.now)
        await #expect(throws: ArchiveThrottle.Paused.self) { try await waiting.value }
        await #expect(throws: ArchiveThrottle.Paused.self) { try await throttle.enter(UUID(), host: "a", priority: .current, isPatient: false) }
        try await throttle.enter(UUID(), host: "b", priority: .stock, isPatient: false)
    }

    @Test func refusalsOfFourItemsInAMinute_countAsBlocked() async {
        let clock = Clock()
        let throttle = Self.throttle(clock)
        func refuse(_ item: String) async { await throttle.note(status: 403, host: "a", item: item, began: clock.now) }

        for _ in 0..<10 { await refuse("one") }
        await refuse("two")
        await refuse("three")
        #expect(await throttle.state == .open, "One item that is refused again and again says nothing about this client")
        clock.pass(30)
        await refuse("four")
        #expect(await throttle.isBlocked)
        clock.pass(31)
        #expect(await throttle.isBlocked == false, "The first three are more than a minute ago")
    }

    @Test func blocked_isSlow_untilSomethingIsServed() async {
        let clock = Clock()
        let throttle = Self.throttle(clock)
        for item in ["1", "2", "3", "4"] { await throttle.note(status: 401, host: "a", item: item, began: clock.now) }
        try? await throttle.enter(UUID(), host: "a", priority: .current)
        #expect(await throttle.outlook(host: "a", priority: .current).isFull)
        await throttle.note(status: 206, host: "a", item: "5", began: clock.now)
        #expect(await throttle.outlook(host: "a", priority: .current).isFull == false, "Private items must not slow the others")
        #expect(await throttle.isBlocked, "But refusals still prove nothing")
    }

    @Test func pauses_growOnlyWhenTheTroubleGoesOn() async {
        let clock = Clock()
        let throttle = Self.throttle(clock)
        let together = clock.now
        for _ in 0..<4 { await throttle.note(status: 503, host: "a", item: "i", began: together - 1) }
        #expect(await throttle.outlook(host: "a", priority: .stock).pause == 0.5, "Four at the same time are one trouble")
        #expect(await throttle.outlook(host: "b", priority: .stock).pause == 0, "Another server is not in trouble")
        clock.pass(0.6)
        await throttle.note(status: 503, host: "a", item: "i", began: clock.now)
        #expect(await throttle.outlook(host: "a", priority: .stock).pause == 1)
        // The late end of a request from before the pause does not end it
        await throttle.note(status: 206, host: "a", item: "i", began: together)
        #expect(await throttle.outlook(host: "a", priority: .stock).pause == 1)

        await throttle.note(status: 503, host: "a", item: "i", retryAfter: 40, began: clock.now)
        #expect(abs(await throttle.outlook(host: "a", priority: .stock).pause - 40) < 0.001)
        clock.pass(41)
        await throttle.note(status: 206, host: "a", item: "i", began: clock.now)
        await throttle.note(status: 503, host: "a", item: "i", began: clock.now)
        #expect(await throttle.outlook(host: "a", priority: .stock).pause == 0.5)
    }

    @Test func tooManyRequests_holdsEveryServer_andANewNetworkForgetsIt() async {
        let clock = Clock()
        let throttle = Self.throttle(clock)
        await throttle.note(status: 429, host: "a", item: "i", retryAfter: 30, began: clock.now)
        #expect(await throttle.outlook(host: "b", priority: .current).pause == 30)
        #expect(await throttle.state == .slowed)
        await throttle.forgetTrouble()
        #expect(await throttle.outlook(host: "b", priority: .current).pause == 0)
        #expect(await throttle.state == .open)
    }

    @Test func waitingOnes_goByPriorityThenByOrder() async throws {
        let throttle = ArchiveThrottle(limits: .init(perHost: 1, total: 1))
        try await throttle.enter(UUID(), host: "a", priority: .stock)
        let order = OSAllocatedUnfairLock(initialState: [String]())
        let raised = UUID()
        let entries: [(String, UUID, StorePriority)] = [("stock 1", UUID(), .stock), ("stock 2", UUID(), .stock), ("raised", raised, .stock),
                                                       ("neighbour", UUID(), .neighbour), ("current", UUID(), .current)]
        var tasks: [Task<Void, Error>] = []
        for (name, id, priority) in entries {
            tasks.append(Task {
                try await throttle.enter(id, host: "a", priority: priority)
                order.withLock { $0.append(name) }
                await throttle.leave(host: "a")
            })
            try await Task.sleep(for: .milliseconds(30))
        }
        let cancelled = Task { try await throttle.enter(UUID(), host: "a", priority: .current) }
        try await Task.sleep(for: .milliseconds(30))
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        await throttle.raise(raised, to: .neighbour)
        await throttle.leave(host: "a")
        for task in tasks { try await task.value }
        #expect(order.withLock { $0 } == ["current", "raised", "neighbour", "stock 1", "stock 2"])
    }

    @Test func retryAfter_isANumberOrADate() throws {
        let url = try #require(URL(string: "https://archive.org/"))
        func seconds(_ text: String?) throws -> Double? {
            let answer = try #require(HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: text.map { ["Retry-After": $0] }))
            return RangeAnswer.retryAfter(answer, now: Date(timeIntervalSince1970: 1_445_412_420))
        }
        #expect(try seconds("120") == 120)
        #expect(try seconds("Wed, 21 Oct 2015 07:28:00 GMT") == 60)
        #expect(try seconds("Wed, 21 Oct 2015 07:20:00 GMT") == 0)
        #expect(try seconds("soon") == nil)
        #expect(try seconds(nil) == nil)
    }
}
