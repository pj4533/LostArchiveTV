//
//  MemoryBudget.swift
//  LostArchiveTV
//
//  How much video data the queues may hold, from the memory of the device and of the app right now.
//

import Foundation

/// The rule itself, without any state, so that it can be checked with the figures of any phone.
///
/// iOS has no fixed limit for an app. It stops the app that uses most when the device runs short, and it tells an app how
/// much it may still take. So the aim is a share of the device's memory for the whole app. What the app uses besides the
/// videos is measured, not assumed, and the videos get the rest. When anything else in the app grows, they get less at
/// once, long before the system warns.
struct MemoryBudget: Equatable {
    /// What was measured. All in bytes.
    struct Reading: Equatable {
        /// Memory of the device.
        var physical: Int64
        /// What the system counts for the app.
        var footprint: Int64
        /// What the app may still take before the system stops it. Nil when the system does not say, as in the simulator.
        var available: Int64?
        /// Video data that the queues count, which is part of `footprint`.
        var held: Int64 = 0
        /// What somebody is about to take and has not taken yet, such as a converter for an old format.
        var reserved: Int64 = 0
    }

    struct Rules: Equatable {
        /// The whole app aims at no more than this share of the device's memory,
        var deviceShare = 0.15
        /// and at no more than this share of what the system allows the app.
        var limitShare = 0.35
        /// What the system allows an app, as a share of the device's memory, where it does not say. Phones with 3 to 8 GB allow
        /// about half and more.
        var assumedLimitShare = 0.4
        /// The app without its videos is taken to need at least this, also while it has not grown to it yet. Otherwise a
        /// launch would load videos that have to go a minute later.
        var leastOther: Int64 = 250_000_000
        /// Never less than this for the videos: the one on screen and its neighbours.
        var least: Int64 = 48_000_000
        /// Never more, however large the device. With 240 MB quick flicks hardly ever find a video that is still loading,
        /// and more than this would only be videos that nobody reaches.
        var most: Int64 = 320_000_000
        /// With this much, the next and previous videos keep their players although they go on downloading, and more
        /// videos are primed ahead.
        var roomy: Int64 = 230_000_000
        /// The app acts as after a memory warning above this share of the device's memory,
        var alarmDeviceShare = 0.3
        /// above this share of what the system allows it,
        var alarmLimitShare = 0.6
        /// or when no more than this share of that, or this much, is left.
        var alarmLeftShare = 0.15
        var alarmLeft: Int64 = 200_000_000
        /// Steps, so that a few megabytes up or down change nothing.
        var step: Int64 = 8_000_000
        /// The queue lets its videos hold up to a quarter more than it plans with, so that nothing is loaded and dropped in
        /// turns. The aim holds for what they really hold.
        var slack = 1.25
        /// Once there is room to spare, it takes this much less to end it. Otherwise the players that the room allows would
        /// end it, and their going would bring it back.
        var roomyMargin: Int64 = 32_000_000
    }

    /// What all videos together may hold.
    var bytes: Int64
    /// There is room to spare.
    var isRoomy: Bool
    /// The app has to let go as after a memory warning.
    var isAlarming: Bool

    /// - Parameter wasRoomy: whether there was room to spare a moment ago.
    init(_ reading: Reading, rules: Rules = Rules(), wasRoomy: Bool = false) {
        let physical = Double(reading.physical)
        let limit = reading.available.map { Double(reading.footprint + $0) } ?? physical * rules.assumedLimitShare
        let aim = Int64(min(physical * rules.deviceShare, limit * rules.limitShare))
        let other = max(reading.footprint - reading.held, rules.leastOther)
        let free = Int64(Double(aim - other - max(0, reading.reserved)) / rules.slack)
        bytes = max(rules.least, min(rules.most, free / rules.step * rules.step))
        isRoomy = bytes >= rules.roomy - (wasRoomy ? rules.roomyMargin : 0)
        let ceiling = Int64(min(physical * rules.alarmDeviceShare, limit * rules.alarmLimitShare))
        let left = reading.available.map { $0 < max(rules.alarmLeft, Int64(limit * rules.alarmLeftShare)) } ?? false
        isAlarming = reading.footprint > ceiling || left
    }

    /// The budget falls at once and rises slowly: what was dropped a moment ago is not loaded again because some
    /// other part of the app gave a little back.
    static func settled(from previous: Int64?, to next: Int64, rise: Int64 = 8_000_000) -> Int64 {
        guard let previous, next > previous else { return next }
        return min(next, previous + rise)
    }
}

/// The one place that knows what the app holds, and who is about to need memory.
@MainActor
final class MemoryLedger {
    static let shared = MemoryLedger()

    /// Something that is about to need memory. Keep it while the memory is needed, then `release()` it.
    @MainActor
    final class Reservation {
        fileprivate weak var ledger: MemoryLedger?
        fileprivate let id = UUID()
        let name: String
        /// What it will still take. What it has taken shows in the app's memory, so lower this as it does.
        var bytes: Int64 { didSet { if bytes != oldValue { ledger?.changed() } } }

        fileprivate init(ledger: MemoryLedger, name: String, bytes: Int64) {
            self.ledger = ledger
            self.name = name
            self.bytes = bytes
        }

        func release() { ledger?.remove(self) }
    }

    private struct Holder {
        weak var owner: AnyObject?
        let held: @MainActor () -> Int64
        let changed: @MainActor () -> Void
        let budget: @MainActor (Int64) -> Void
        /// It had room to spare a moment ago.
        var wasRoomy = false
    }

    var rules = MemoryBudget.Rules()
    /// Reads the device. Tests put their own figures here.
    var measure: @MainActor () -> (physical: Int64, footprint: Int64, available: Int64?) = MemoryLedger.device

    /// How often the device is measured, in seconds.
    var interval = 1.0
    /// What was counted within this many seconds is taken to be in the app's memory still. The count falls the moment a
    /// feed lets go, and the memory a moment later: for that moment everything else in the app seemed to have grown by as
    /// much, and a list that had just opened started with the smallest budget.
    var releaseTime = 5.0

    private var holders: [Holder] = []
    private var counted: [(at: Double, held: Int64)] = []
    private var reservations: [Reservation] = []
    private var settled: Int64?
    private var wasRoomy = false
    private var last: (budget: MemoryBudget, at: Double)?

    /// - Parameters:
    ///   - held: the video data that `owner` counts.
    ///   - changed: called when somebody reserves memory, so that `owner` lets go before it is taken.
    ///   - budget: called with every new budget of the whole app, for an `owner` that never asks.
    func register(_ owner: AnyObject, held: @escaping @MainActor () -> Int64, changed: @escaping @MainActor () -> Void = {},
                  budget: @escaping @MainActor (Int64) -> Void = { _ in }) {
        holders.removeAll { $0.owner == nil || $0.owner === owner }
        holders.append(Holder(owner: owner, held: held, changed: changed, budget: budget))
    }

    /// The byte store of these films is one more holder, and its limit follows the budget. Costs nothing when it is one already.
    func count(_ films: FilmSessions) {
        guard !holders.contains(where: { $0.owner === films }) else { return }
        register(films, held: { [weak films] in films?.storeBytes ?? 0 }, budget: { [weak films] in films?.setBudget($0) })
        // A film whose pictures are converted announces here what that will take
        films.ledger = self
        films.setBudget(budget.bytes)
    }

    /// Announces memory that will be needed for something else than the queues' videos. They give it up at once, the ones
    /// furthest from the video on screen first.
    func reserve(_ bytes: Int64, for name: String) -> Reservation {
        let reservation = Reservation(ledger: self, name: name, bytes: bytes)
        reservations.append(reservation)
        changed()
        return reservation
    }

    var reserved: Int64 { reservations.reduce(0) { $0 + $1.bytes } }

    /// The budget of the whole app. Measured once a second at most.
    var budget: MemoryBudget {
        let now = ProcessInfo.processInfo.systemUptime
        if let last, now - last.at < interval { return last.budget }
        let device = measure()
        counted.removeAll { now - $0.at > releaseTime }
        counted.append((now, holders.reduce(Int64(0)) { $0 + ($1.owner == nil ? 0 : $1.held()) }))
        let held = counted.reduce(Int64(0)) { max($0, $1.held) }
        var budget = MemoryBudget(.init(physical: device.physical, footprint: device.footprint, available: device.available,
                                        held: held, reserved: reserved), rules: rules, wasRoomy: wasRoomy)
        let risen = MemoryBudget.settled(from: settled, to: budget.bytes)
        // Not yet as much as the rule says, so not yet the room that goes with it
        if risen < budget.bytes { budget.isRoomy = wasRoomy && budget.isRoomy }
        budget.bytes = risen
        let isNew = settled != risen
        settled = risen
        wasRoomy = budget.isRoomy
        last = (budget, now)
        if isNew { holders.forEach { $0.budget(risen) } }
        return budget
    }

    /// What `owner` may hold: the budget less what the others hold, such as a feed that waits behind a list.
    func bytes(for owner: AnyObject) -> Int64 {
        let others = holders.reduce(Int64(0)) { $0 + ($1.owner == nil || $1.owner === owner ? 0 : $1.held()) }
        return max(rules.least, budget.bytes - others)
    }

    /// Whether there is room to spare for `owner`. The whole app may have it while a list that has opened does not: Home and the
    /// rows hold their part.
    func isRoomy(for owner: AnyObject) -> Bool {
        let share = bytes(for: owner)
        guard let index = holders.firstIndex(where: { $0.owner === owner }) else { return budget.isRoomy }
        let isRoomy = budget.isRoomy && share >= rules.roomy - (holders[index].wasRoomy ? rules.roomyMargin : 0)
        holders[index].wasRoomy = isRoomy
        return isRoomy
    }

    private func remove(_ reservation: Reservation) {
        reservations.removeAll { $0.id == reservation.id }
        changed()
    }

    private func changed() {
        last = nil
        holders.removeAll { $0.owner == nil }
        for holder in holders { holder.changed() }
    }

    private static func device() -> (physical: Int64, footprint: Int64, available: Int64?) {
        var physical = Int64(clamping: ProcessInfo.processInfo.physicalMemory)
        #if DEBUG
        // The simulator has the memory of the Mac. `SIMULATED_MEMORY_GB=3` makes the app plan as on a small phone.
        if let value = ProcessInfo.processInfo.environment["SIMULATED_MEMORY_GB"], let size = Double(value) {
            physical = Int64(size * 1_000_000_000)
        }
        #endif
        let available = Int64(MemoryGauge.availableMB) * 1_000_000
        return (physical, Int64(MemoryGauge.footprintMB) * 1_000_000, available > 0 ? available : nil)
    }
}
