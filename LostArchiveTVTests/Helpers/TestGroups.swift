//
//  TestGroups.swift
//  LostArchiveTVTests
//
//  Which tests with players run at the same time. Reliable results come first: a test that measures anything runs by itself.
//

import Foundation
import Synchronization
import Testing

/// One test after another, with nothing beside it once the ordinary unit tests are done. Everything belongs here that checks how long
/// something takes, how often a player waited or where it is in the film, that counts memory, or that announces something to the
/// whole app. When in doubt, a test belongs here.
@Suite(.serialized, .alone)
enum QueueSuites {}

/// Tests that mainly wait and measure nothing: two at the same time, and none while a test of `QueueSuites` runs.
@Suite(.alone, .twoAtOnce)
enum WaitingSuites {}

// MARK: - How it works

extension Trait where Self == AloneTrait {
    /// The whole suite waits until no other suite with this trait is running.
    static var alone: Self { Self() }
}

extension Trait where Self == PlacesTrait {
    /// Every test of the suite takes one of two places while it runs. Each argument of a test counts as a test.
    static var twoAtOnce: Self { Self() }
}

extension Trait where Self == FirstTrait {
    /// For a suite whose tests cannot run beside each other, so that the group does not wait for them in the end.
    static var goesFirst: Self { Self() }
}

struct AloneTrait: SuiteTrait, TestScoping {
    private static let place = Places(1)

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        // The waiting tests go first, while the ordinary unit tests keep the Mac busy
        if test.name == "QueueSuites" { try await Task.sleep(for: .milliseconds(500)) }
        await Self.place.take(.newTest)
        defer { Self.place.giveBack() }
        try await function()
    }
}

struct FirstTrait: SuiteTrait, TestScoping {
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        try await PlacesTrait.$rank.withValue(.first) { try await function() }
    }
}

struct PlacesTrait: SuiteTrait, TestTrait, TestScoping {
    private static let places = Places(2)
    /// The place that a test function has waited for, until its first case takes it.
    @TaskLocal private static var reserved: Reserved?
    @TaskLocal fileprivate static var rank = Places.Rank.newTest

    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? { test.isSuite ? nil : self }

    /// Called for the function and then for each of its cases. The time limit of a test begins between the two, so the long wait has to
    /// come before that.
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else {
            await Self.places.take(Self.rank)
            let reserved = Reserved()
            defer { if reserved.use() { Self.places.giveBack() } }
            return try await Self.$reserved.withValue(reserved) { try await function() }
        }
        if Self.reserved?.use() != true { await Self.places.take(.startedTest) }
        let began = ProcessInfo.processInfo.systemUptime
        defer {
            Self.places.giveBack()
            // The time in the test report includes the wait
            print("TOOK \(String(format: "%.1f", ProcessInfo.processInfo.systemUptime - began)) s: \(test.name)")
        }
        try await function()
    }

    private final class Reserved: Sendable {
        private let isUsed = Mutex(false)
        /// - Returns: true for the first caller only.
        func use() -> Bool { isUsed.withLock { used in defer { used = true }; return !used } }
    }
}

/// A number of places, given out in the order of asking within each rank.
private final class Places: Sendable {
    enum Rank: Int { case startedTest, first, newTest }

    private struct State {
        var free: Int
        var waiting: [(rank: Rank, begin: CheckedContinuation<Void, Never>)] = []
    }

    private let state: Mutex<State>

    init(_ count: Int) { state = Mutex(State(free: count)) }

    func take(_ rank: Rank) async {
        await withCheckedContinuation { begin in
            let isFree = state.withLock { state in
                guard state.free == 0 else { state.free -= 1; return true }
                state.waiting.append((rank, begin))
                return false
            }
            if isFree { begin.resume() }
        }
    }

    func giveBack() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard let index = state.waiting.indices.min(by: { state.waiting[$0].rank.rawValue < state.waiting[$1].rank.rawValue }) else {
                state.free += 1
                return nil
            }
            return state.waiting.remove(at: index).begin
        }
        next?.resume()
    }
}
