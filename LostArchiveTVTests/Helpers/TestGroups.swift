//
//  TestGroups.swift
//  LostArchiveTVTests
//
//  Which tests run at the same time. Most tests with real players spend their time waiting: for a film to play, for a slow
//  server, for a deadline. So they wait together, except where one would disturb what another one measures.
//

import Foundation
import Synchronization
import Testing

/// Tests that need the app for themselves run here, one after another: they check how quickly something happens, count the app's
/// memory, or announce something to the whole app, such as a memory warning. When in doubt, a test belongs here.
@Suite(.serialized, .alone)
enum QueueSuites {}

/// Tests that mostly wait, and share nothing with each other: four at the same time, and none while a test of `QueueSuites` runs.
/// Every one has its own queue, server and films. No limit here is close to what it takes on a quiet Mac.
@Suite(.alone, .places(.sideBySide))
enum SideBySideSuites {}

/// Films without a queue: they play or stand still in a player of their own, or are read. They need so little of the Mac that two of them run beside
/// everything else.
@Suite(.places(.quiet))
enum QuietSuites {}

// MARK: - How it works

extension Trait where Self == AloneTrait {
    /// The whole suite waits until no other suite with this trait is running.
    static var alone: Self { Self() }
}

extension Trait where Self == PlacesTrait {
    /// Every test of the suite takes one of these places while it runs. Each argument of a test counts as a test.
    static func places(_ places: Places) -> Self { Self(places: places) }
}

extension Trait where Self == FirstTrait {
    /// For suites that would keep the whole group waiting in the end: very long tests, or many that cannot run beside each other.
    static var goesFirst: Self { Self() }
}

extension Trait where Self == SilenceTrait {
    /// For a test of `QueueSuites` that even the quiet films would disturb: none of them plays while it runs.
    static var withoutQuietFilms: Self { Self() }
}

struct AloneTrait: SuiteTrait, TestScoping {
    private static let place = Places(1)

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        // At the start the ordinary unit tests keep the Mac busy, which matters least to the tests that wait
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

struct SilenceTrait: TestTrait, TestScoping {
    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? { testCase == nil ? self : nil }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        // Only one test of `QueueSuites` runs at a time, so no two of them can wait for each other's half
        for _ in 0..<Places.quiet.count { await Places.quiet.take(.silence) }
        defer { for _ in 0..<Places.quiet.count { Places.quiet.giveBack() } }
        try await function()
    }
}

struct PlacesTrait: SuiteTrait, TestTrait, TestScoping {
    fileprivate let places: Places
    /// The place that a test function has waited for, until its first case takes it.
    @TaskLocal private static var reserved: Reserved?
    @TaskLocal fileprivate static var rank = Places.Rank.newTest

    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? { test.isSuite ? nil : self }

    /// Called for the function and then for each of its cases. The time limit of a test begins between the two, so the long wait has to
    /// come before that.
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else {
            await places.take(Self.rank)
            let reserved = Reserved()
            defer { if reserved.use() { places.giveBack() } }
            return try await Self.$reserved.withValue(reserved) { try await function() }
        }
        if Self.reserved?.use() != true { await places.take(.startedTest) }
        let began = ProcessInfo.processInfo.systemUptime
        defer {
            places.giveBack()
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
final class Places: Sendable {
    static let sideBySide = Places(4), quiet = Places(2)

    enum Rank: Int { case silence, startedTest, first, newTest }

    private struct State {
        var free: Int
        var waiting: [(rank: Rank, begin: CheckedContinuation<Void, Never>)] = []
    }

    let count: Int
    private let state: Mutex<State>

    init(_ count: Int) {
        self.count = count
        state = Mutex(State(free: count))
    }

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
