import Foundation
import Testing
@testable import LATV

/// Random runs with fixed seeds. `SYNC_RUNS` makes more of them, see `scripts/synccore-check.sh`.
/// Few in the app: they need the main thread, and tests that wait for a player run at the same time.
@MainActor
struct SyncSimulationTests {
    private static let runs = ProcessInfo.processInfo.environment["SYNC_RUNS"].flatMap(Int.init) ?? 2
    /// `SYNC_SEED` repeats a single run and prints it
    private static let traces = ProcessInfo.processInfo.environment["SYNC_SEED"] != nil
    private static let seeds = ProcessInfo.processInfo.environment["SYNC_SEED"].flatMap(Int.init).map { $0..<($0 + 1) } ?? 0..<runs

    @Test(arguments: [
        SyncSimulation.Troubles(),
        SyncSimulation.Troubles(clocks: true),
        SyncSimulation.Troubles(offAndOn: true),
        SyncSimulation.Troubles(kills: true),
        SyncSimulation.Troubles(damage: true),
        SyncSimulation.Troubles(clocks: true, offAndOn: true, kills: true, damage: true)
    ])
    func nothingIsLost_nothingComesBack_andAllDevicesAgree(troubles: SyncSimulation.Troubles) async throws {
        var checked = 0
        for seed in Self.seeds {
            // Other tests need the main thread too
            await Task.yield()
            let result = try SyncSimulation.run(seed: seed, troubles: troubles, traces: Self.traces)
            checked += result.checkedItems
            #expect(result.problems == [], "seed \(seed), \(troubles)")
        }
        #expect(checked > Self.seeds.count * 5)
    }

    /// With "Use iCloud" and "Use This iPhone" things go on purpose, but everybody still has to agree.
    @Test
    func anyAnswers_leaveAllDevicesEqual() async throws {
        for seed in Self.seeds {
            // Other tests need the main thread too
            await Task.yield()
            let troubles = SyncSimulation.Troubles(offAndOn: true, kills: true)
            let result = try SyncSimulation.run(seed: seed, troubles: troubles, choices: SyncChoice.allCases, traces: Self.traces)
            #expect(result.problems == [], "seed \(seed)")
        }
    }
}
