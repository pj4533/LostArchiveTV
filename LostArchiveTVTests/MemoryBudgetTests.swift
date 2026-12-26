//
//  MemoryBudgetTests.swift
//  LostArchiveTVTests
//
//  How much video data the queues may hold on small and on large phones, and that they give it up from the far end.
//

import Foundation
import Testing
@testable import LATV

private let megabyte: Int64 = 1_000_000
private let gigabyte: Int64 = 1_000_000_000

/// The rule alone, with the figures of phones.
struct MemoryBudgetTests {
    private func reading(gigabytes: Double, footprint: Int64, available: Int64?, held: Int64 = 0, reserved: Int64 = 0) -> MemoryBudget.Reading {
        .init(physical: Int64(gigabytes * Double(gigabyte)), footprint: footprint * megabyte, available: available.map { $0 * megabyte },
              held: held * megabyte, reserved: reserved * megabyte)
    }

    /// An iPhone SE of the second generation has 3 GB, the smallest that runs iOS 26.
    @Test
    func smallPhone_getsAboutWhatTheFixedLimitWas() {
        let budget = MemoryBudget(reading(gigabytes: 3, footprint: 400, available: 1400, held: 150))
        // 15% of the device, less 250 MB for the rest of the app. The queue may go a quarter over what it plans with.
        #expect(budget.bytes == 160 * megabyte)
        #expect(!budget.isRoomy && !budget.isAlarming)
    }

    @Test
    func phoneWith4GB_hasRoomToSpare() {
        let budget = MemoryBudget(reading(gigabytes: 4, footprint: 450, available: 1550, held: 200))
        #expect(budget.bytes == 280 * megabyte)
        #expect(budget.isRoomy && !budget.isAlarming)
    }

    @Test(arguments: [6.0, 8, 12])
    func largerPhones_getTheMost_andNoMore(gigabytes: Double) {
        let budget = MemoryBudget(reading(gigabytes: gigabytes, footprint: 450, available: Int64(gigabytes * 500) - 450, held: 200))
        #expect(budget.bytes == MemoryBudget.Rules().most)
        #expect(budget.isRoomy && !budget.isAlarming)
    }

    /// What the app takes besides the videos comes off at once, megabyte for megabyte.
    @Test
    func whatTheRestOfTheAppTakes_comesOffTheVideos() {
        let calm = MemoryBudget(reading(gigabytes: 4, footprint: 500, available: 1500, held: 200))
        let grown = MemoryBudget(reading(gigabytes: 4, footprint: 700, available: 1300, held: 200))
        #expect(calm.bytes == 240 * megabyte && grown.bytes == 80 * megabyte)
        // Videos that the queues hold are not counted against themselves
        let full = MemoryBudget(reading(gigabytes: 4, footprint: 700, available: 1300, held: 400))
        #expect(full.bytes == calm.bytes)
    }

    @Test
    func never_lessThanTheVideoOnScreenAndItsNeighboursNeed() {
        let budget = MemoryBudget(reading(gigabytes: 3, footprint: 800, available: 100, held: 50))
        #expect(budget.bytes == MemoryBudget.Rules().least)
    }

    /// The whole app with its videos at their most, which is a quarter over the plan. Measured in the simulator, it takes 200 to
    /// 290 MB without them. iOS allows an app about half of the device's memory.
    @Test(arguments: [4.0, 6, 8], [200, 250, 290] as [Int64])
    func wholeApp_staysFarBelowWhatTheSystemAllows(gigabytes: Double, other: Int64) {
        let limit = Int64(gigabytes * 500)
        // It fills up step by step, as in the app
        var held: Int64 = 0, budget = MemoryBudget(reading(gigabytes: gigabytes, footprint: other, available: limit - other))
        for _ in 0..<20 {
            held = budget.bytes / megabyte * 5 / 4
            budget = MemoryBudget(reading(gigabytes: gigabytes, footprint: other + held, available: limit - other - held, held: held))
        }
        #expect(!budget.isAlarming)
        #expect(other + held <= limit * 35 / 100, "\(other + held) of \(limit) MB")
        #expect(other + held <= 700)
    }

    /// The system's own limit counts where it is lower than the share of the device.
    @Test
    func aLowLimitOfTheSystem_counts() {
        let budget = MemoryBudget(reading(gigabytes: 8, footprint: 300, available: 900, held: 50))
        // 35% of 1200 MB, less the 250 MB that the app takes without videos, less the quarter, in steps of 8
        #expect(budget.bytes == 136 * megabyte)
    }

    /// The simulator does not say how much is left.
    @Test
    func unknownLimit_isTakenFromTheSizeOfTheDevice() {
        // 35% of the 40% of 3 GB that the system is taken to allow, less 250 MB
        #expect(MemoryBudget(reading(gigabytes: 3, footprint: 300, available: nil, held: 50)).bytes == 136 * megabyte)
        #expect(MemoryBudget(reading(gigabytes: 16, footprint: 300, available: nil)).bytes == MemoryBudget.Rules().most)
    }

    /// Converting an old format takes up to 280 MB for a while.
    @Test
    func reservedMemory_comesOff_andLargePhonesHardlyNotice() {
        let small = MemoryBudget(reading(gigabytes: 3, footprint: 400, available: 1400, held: 150, reserved: 180))
        #expect(small.bytes == MemoryBudget.Rules().least)
        let middle = MemoryBudget(reading(gigabytes: 4, footprint: 450, available: 1550, held: 200, reserved: 180))
        #expect(middle.bytes == 136 * megabyte && !middle.isRoomy)
        let large = MemoryBudget(reading(gigabytes: 8, footprint: 450, available: 3500, held: 200, reserved: 280))
        #expect(large.bytes == MemoryBudget.Rules().most)
    }

    @Test
    func alarm_comesLongBeforeTheSystemsLimit() {
        #expect(!MemoryBudget(reading(gigabytes: 3, footprint: 600, available: 1200)).isAlarming)
        // 30% of the device
        #expect(MemoryBudget(reading(gigabytes: 3, footprint: 950, available: 850)).isAlarming)
        // 60% of what the system allows
        #expect(MemoryBudget(reading(gigabytes: 8, footprint: 800, available: 400)).isAlarming)
        // Little left
        #expect(MemoryBudget(reading(gigabytes: 8, footprint: 300, available: 150)).isAlarming)
        #expect(!MemoryBudget(reading(gigabytes: 16, footprint: 900, available: nil)).isAlarming)
    }

    /// More in use never means more for the videos, whatever the phone.
    @Test
    func budget_neverGrowsWithTheAppsMemory() {
        for gigabytes in [3.0, 4, 6, 8] {
            let limit = Int64(gigabytes * 500)
            var last = Int64.max
            for footprint in stride(from: Int64(100), through: limit - 50, by: 25) {
                let budget = MemoryBudget(reading(gigabytes: gigabytes, footprint: footprint, available: limit - footprint, held: 100))
                #expect(budget.bytes <= last && budget.bytes >= MemoryBudget.Rules().least)
                last = budget.bytes
            }
        }
    }

    /// The players that the room allows take memory themselves.
    @Test
    func roomToSpare_doesNotComeAndGoWithAFewMegabytes() {
        let edge = reading(gigabytes: 4, footprint: 550, available: 1450, held: 200)
        #expect(MemoryBudget(edge).bytes == 200 * megabyte)
        #expect(!MemoryBudget(edge).isRoomy && MemoryBudget(edge, wasRoomy: true).isRoomy)
        let less = reading(gigabytes: 4, footprint: 600, available: 1400, held: 200)
        #expect(!MemoryBudget(less, wasRoomy: true).isRoomy)
    }

    @Test
    func budget_fallsAtOnce_andRisesSlowly() {
        #expect(MemoryBudget.settled(from: nil, to: 300 * megabyte) == 300 * megabyte)
        #expect(MemoryBudget.settled(from: 300 * megabyte, to: 120 * megabyte) == 120 * megabyte)
        #expect(MemoryBudget.settled(from: 120 * megabyte, to: 300 * megabyte) == 128 * megabyte)
    }
}

extension QueueSuites {
/// The queue with a budget that follows the memory.
@MainActor
@Suite(.serialized)
struct MemoryLedgerTests {
    private func library(_ server: TestVideoServer, seconds: Double = 30) async throws -> Library {
        var entries: [String: Library.Entry] = [:]
        for index in 0..<80 { entries["p\(index)"] = .plays([try server.url("ok", "p\(index).mp4")]) }
        return Library(good: try await QueueTestClips.shared.clip(seconds: seconds), entries)
    }

    private func list() -> ListFeedSource { ListFeedSource(items: { identifiers((0..<80).map { "p\($0)" }) }) }

    /// A device where exactly `bytes` are free for videos, whatever the test process itself uses.
    private func makeLedger(bytes: Int64, roomy: Int64 = .max) -> MemoryLedger {
        let ledger = MemoryLedger()
        ledger.rules = .init(deviceShare: 1, limitShare: 1, assumedLimitShare: 1, leastOther: 0, least: 1, most: .max, roomy: roomy, step: 1, slack: 1)
        ledger.measure = { (bytes, 0, nil) }
        return ledger
    }

    private func settings(_ ledger: MemoryLedger) -> PlaybackQueue.Configuration {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.slowAfter = 10
        configuration.stallDeadline = 5
        configuration.mostBytes = nil
        configuration.ledger = ledger
        return configuration
    }

    /// Home lets go of 180 MB when a list opens. The count falls at that moment, the memory a moment later. In between,
    /// the rest of the app seemed to have grown by 180 MB, and the list began with the smallest budget.
    @Test
    func whatWasJustReleased_isNotTakenForTheRestOfTheApp() async throws {
        final class Feed { var held: Int64 = 200_000_000 }
        let feed = Feed(), ledger = MemoryLedger()
        var footprint: Int64 = 500_000_000
        ledger.measure = { (4_000_000_000, footprint, 1_500_000_000) }
        ledger.interval = 0
        ledger.releaseTime = 0.4
        ledger.register(feed, held: { feed.held })
        let before = ledger.budget.bytes
        #expect(before == 240_000_000)
        feed.held = 20_000_000
        #expect(ledger.budget.bytes == before, "the memory is not free yet")
        // It was freed
        footprint = 320_000_000
        try await Task.sleep(for: .milliseconds(600))
        #expect(ledger.budget.bytes == before)
        // It was not: something else took it
        footprint = 500_000_000
        try await Task.sleep(for: .milliseconds(600))
        #expect(ledger.budget.bytes == 96_000_000)
    }

    /// A list on a phone with 4 GB: the app has room to spare, but Home and the rows hold a part of it.
    @Test
    func roomToSpare_isMeasuredByTheShareOfTheFeed() {
        final class Feed { var held: Int64 = 0 }
        let home = Feed(), list = Feed(), ledger = MemoryLedger()
        ledger.measure = { (4_000_000_000, 250_000_000 + home.held + list.held, 1_500_000_000) }
        ledger.interval = 0
        ledger.register(home, held: { home.held })
        ledger.register(list, held: { list.held })
        #expect(ledger.budget.bytes == 280_000_000)
        #expect(ledger.isRoomy(for: home) && ledger.isRoomy(for: list))
        home.held = 70_000_000
        #expect(ledger.isRoomy(for: list), "a little less does not end it: \(ledger.bytes(for: list))")
        home.held = 100_000_000
        #expect(ledger.budget.isRoomy)
        #expect(!ledger.isRoomy(for: list) && ledger.bytes(for: list) == 180_000_000)
        #expect(ledger.isRoomy(for: home), "it has its own part and what the list leaves")
        home.held = 70_000_000
        #expect(!ledger.isRoomy(for: list), "and it does not come back at the same place")
        home.held = 40_000_000
        #expect(ledger.isRoomy(for: list))
    }

    /// A converter announces what it needs. The videos far away go, and the ones a swipe needs next stay.
    @Test
    func reservedMemory_isTakenFromTheFarEnd_andComesBack() async throws {
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let size = Int64(try Data(contentsOf: clip).count)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let ledger = makeLedger(bytes: size * 24)
        let queue = makeQueue(list(), try await library(server), settings(ledger))
        queue.typicalBytes = size
        queue.start()
        for _ in 0..<6 {
            await eventually("stocked") { queue.readyAhead(3) }
            queue.advance()
        }
        await eventually("stocked on both sides", within: 20) {
            queue.readyAhead(3) && queue.ahead.prefix(10).allSatisfy(\.isSwipeReady) && queue.behind.suffix(5).allSatisfy(\.isSwipeReady)
        }
        let far = queue.ahead[9], near = Array(queue.ahead.prefix(3) + queue.behind.suffix(2))

        let reservation = ledger.reserve(size * 16, for: "converter")
        // At once: whoever reserves is about to take it
        #expect(queue.mostBytes == size * 8)
        #expect(!far.holdsData && queue.heldBytes <= size * 10, "\(queue.heldBytes / size) clips")
        #expect(near.allSatisfy(\.isSwipeReady) && near.allSatisfy(\.holdsData), "the nearest stay")
        await always("it stays that way", for: 1) { !far.holdsData && near.allSatisfy(\.isSwipeReady) }

        reservation.release()
        await eventually("stocked again", within: 30) { queue.ahead.prefix(10).allSatisfy(\.isSwipeReady) }
        queue.endSession()
    }

    /// What the queue counts is all there is: whatever it has let go of is really gone, after many swipes both ways.
    @Test
    func manySwipes_leaveNoPlayersItemsOrFilmsBehind() async throws {
        final class Weak { weak var object: AnyObject?; init(_ object: AnyObject) { self.object = object } }
        let clip = try await QueueTestClips.shared.clip(seconds: 30)
        let size = Int64(try Data(contentsOf: clip).count)
        let server = try await TestVideoServer.start(serving: clip)
        defer { server.stop() }
        let queue = makeQueue(list(), try await library(server), settings(makeLedger(bytes: size * 12)))
        queue.typicalBytes = size
        queue.start()
        var players: [ObjectIdentifier: Weak] = [:], items = players, assets = players
        func note() {
            for slot in queue.allSlots {
                if let player = slot.player {
                    players[ObjectIdentifier(player)] = Weak(player)
                    if let item = player.currentItem { items[ObjectIdentifier(item)] = Weak(item) }
                }
                if slot.holdsData, let asset = slot.video?.asset { assets[ObjectIdentifier(asset)] = Weak(asset) }
            }
        }
        for step in 0..<70 {
            let isBack = step % 7 > 4
            await eventually("ready", within: 15) { note(); return (isBack ? queue.previous : queue.next)?.isSwipeReady == true }
            if isBack { queue.goBack() } else { queue.advance() }
            note()
        }
        // Many more came by than can be held. An address can be used again, so this counts too few, never too many.
        #expect(assets.count > 20 && items.count > 20)
        await eventually("only what is counted is left", within: 10) {
            note()
            let alive = { (seen: [ObjectIdentifier: Weak]) in seen.values.filter { $0.object != nil }.count }
            // Each planned video has an asset. Only the ones that hold data were noted, and those may be let go by now.
            return alive(players) <= queue.playerCount && alive(items) <= queue.playerCount && alive(assets) <= queue.allSlots.count
        }
        let ends = (players.count, items.count, assets.count)
        queue.endSession()
        await eventually("and nothing after the end, of \(ends)", within: 10) {
            [players, items, assets].allSatisfy { $0.values.allSatisfy { $0.object == nil } }
        }
    }

    /// A paused player goes on downloading, so with little memory the next and previous videos give theirs up after a
    /// while. With memory to spare they keep it, and a swipe after a minute finds a player that is ready.
    @Test(arguments: [true, false])
    func nextAndPrevious_keepTheirPlayers_whileThereIsRoom(isRoomy: Bool) async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        let ledger = makeLedger(bytes: 400_000_000, roomy: isRoomy ? 300_000_000 : .max)
        var configuration = settings(ledger)
        configuration.fullBytes = 1_000_000
        configuration.settledAfter = 0.5
        configuration.slimsAfter = 0.3
        let queue = makeQueue(list(), try await library(server, seconds: 120), configuration)
        queue.start()
        await eventually("loaded") { queue.readyAhead(1) }
        queue.advance()
        await eventually("full", within: 20) {
            [queue.next, queue.previous].allSatisfy { $0?.isSwipeReady == true && ($0?.heldBytes ?? 0) > 1_000_000 }
        }
        if isRoomy {
            // The one that was further away had given its player up, and gets it back as the next one
            await eventually("both have players") { queue.next?.isReady == true && queue.previous?.isReady == true }
            await always("they keep their players", for: 2) { queue.next?.player != nil && queue.previous?.player != nil }
            #expect(queue.next?.isReady == true && queue.previous?.isReady == true)
        } else {
            await eventually("they rest", within: 5) { queue.next?.player == nil && queue.previous?.player == nil }
            #expect(queue.next?.isPrimed == true && queue.previous?.isPrimed == true)
            #expect((queue.next?.bufferedAhead ?? 0) > 0, "the buffer display shows what a resting video holds")
        }
        queue.endSession()
    }

    /// More of the stock where the user is going, as long as the memory is there.
    @Test(arguments: [true, false])
    func stockAhead_isDeeper_whileThereIsRoom(isRoomy: Bool) async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 30))
        defer { server.stop() }
        let ledger = makeLedger(bytes: 400_000_000, roomy: isRoomy ? 300_000_000 : .max)
        let queue = makeQueue(list(), try await library(server), settings(ledger))
        queue.start()
        let depth = PlaybackQueue.Configuration().primeDepth
        await eventually("stocked", within: 30) { queue.ahead.prefix(depth).allSatisfy(\.isSwipeReady) }
        if isRoomy {
            await eventually("deeper", within: 20) { queue.ahead.prefix(depth + 4).allSatisfy(\.isSwipeReady) }
        } else {
            await always("no deeper", for: 2) { queue.ahead.dropFirst(depth).allSatisfy { !$0.holdsData } }
        }
        queue.endSession()
    }

    /// A player that waits does not keep its first pictures decoded, and then starts as slowly as one without them. Next
    /// and previous decode them again while they wait.
    @Test
    func nextAndPrevious_decodeTheirFirstPicturesAgain_whileTheyWait() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        var configuration = settings(makeLedger(bytes: 400_000_000, roomy: 300_000_000))
        configuration.prerollAge = 0.6
        let queue = makeQueue(list(), try await library(server, seconds: 120), configuration)
        queue.start()
        await eventually("loaded") { queue.readyAhead(1) }
        queue.advance()
        await eventually("both do it", within: 20) {
            queue.next?.isReady == true && queue.previous?.isReady == true
                && queue.next?.prerollRefreshed != nil && queue.previous?.prerollRefreshed != nil
        }
        let first = queue.next?.prerollRefreshed ?? .infinity
        await eventually("and again") { (queue.next?.prerollRefreshed ?? 0) > first }
        #expect(queue.next?.isReady == true && queue.next?.player?.rate == 0, "it stays ready, and does not play")
        queue.endSession()
    }
}
}
