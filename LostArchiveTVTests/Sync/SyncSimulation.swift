//
//  SyncSimulation.swift
//  LostArchiveTVTests
//
//  Devices that carry out what the sync core says, in the order of docs/icloud_sync.md, and can be killed after every save.
//

import Foundation
#if canImport(LATV)
@testable import LATV
#endif

struct Killed: Error {}

@MainActor
final class SimulatedDevice {
    /// What survives when the app is killed
    struct Disk {
        var lists: SyncLists
        var memory: SyncMemory?
        var copies: [SyncLists] = []
        var hasAddedALF = false
    }

    let kind: String
    let cloud: FakeCloud
    var disk: Disk
    var vendor: String
    var now: () -> Date
    /// The save after which the app is killed, counted from 1
    var killAfter: Int?
    private(set) var saves = 0
    private(set) var savesOfLists = 0
    private(set) var setsDeleted: Set<String> = []
    /// What the last cycle or start did, for tests
    private(set) var log: [String] = []
    private(set) var lastHold: SyncHold?
    /// Device ids that this device may never write again
    private var given: Set<DeviceID> = []
    private(set) var faults: [String] = []
    private var ids = 0

    // Ways to break the order on purpose, to see that the tests notice
    var savesMemoryFirst = false
    var forgetsIncoming = false

    init(_ kind: String, _ lists: SyncLists, account: FakeAccount, now: @escaping () -> Date) {
        self.kind = kind
        vendor = "vendor-\(kind)"
        cloud = FakeCloud(account)
        disk = Disk(lists: lists)
        self.now = now
    }

    var isOn: Bool { disk.memory?.isOn == true }
    var lists: SyncLists { disk.lists }
    var device: DeviceID { disk.memory?.device ?? "" }
    var reading: CloudReading { CloudReading(values: cloud.values(), prefix: syncTestPrefix) }
    private var alfWasDeleted: Bool { disk.hasAddedALF && !disk.lists.presets.contains(where: SyncSeed.isALF) }

    /// Not random, so that a seed always gives the same run
    private func newDevice() -> DeviceID {
        ids += 1
        return String("\(kind)\(String(ids, radix: 36))zzzzzzzz".prefix(8))
    }

    // MARK: - The user

    func remove(_ removal: SyncRemoval) {
        switch removal {
        case .preset(let id):
            disk.lists.presets.removeAll { $0.id == id }
        case .favorite(let identifier):
            disk.lists.favorites.removeAll { $0.identifier == identifier }
        case .video(let identifier, let id):
            edit(id) { $0.savedIdentifiers.removeAll { $0.identifier == identifier } }
        case .collection(let name, let id):
            edit(id) { $0.enabledCollections.removeAll { $0 == name } }
        }
        if isOn { disk.memory?.note(removal) }
    }

    func edit(_ id: String, _ change: (inout FeedPreset) -> Void) {
        guard let index = disk.lists.presets.firstIndex(where: { $0.id == id }) else { return }
        change(&disk.lists.presets[index])
    }

    func addFavorite(_ identifier: String) {
        disk.lists.favorites.insert(.sync(identifier, date: now().timeIntervalSinceReferenceDate), at: 0)
    }

    func turnOff() {
        disk.memory?.turnOff()
    }

    // MARK: - Turning on

    func decision(device: DeviceID = "preview0") -> SyncDecision {
        let reading = self.reading
        return SyncStart.decide(lists: disk.lists, sets: Array(reading.sets.values), mine: SyncState(), isFirst: true, reading: reading,
                                alfWasDeleted: alfWasDeleted, device: device, now: now())
    }

    /// Turns sync on. Returns what was found. Without a choice, nothing happens when a question has to be asked.
    @discardableResult
    func turnOn(_ choice: SyncChoice? = nil) throws -> String {
        let device = newDevice()
        let reading = self.reading
        let outcome: SyncOutcome
        let found: String
        switch decision(device: device) {
        case .needsNewerApp:
            return "newer"
        case .nothingFound:
            found = "nothing"
            guard choice != nil else { return found }
            outcome = SyncStart.apply(.merge, lists: disk.lists, cloud: SyncState(), mine: SyncState(), isFirst: true, seeds: .keep,
                                      alfWasDeleted: alfWasDeleted, device: device, now: now())
        case .same(let result): (found, outcome) = ("same", result)
        case .takeCloud(let result): (found, outcome) = ("take", result)
        case .ask(let preview):
            found = preview.isIncomplete ? "incomplete" : "ask"
            // While something is missing, Merge is all that can be answered
            guard let choice, let result = preview.outcomes[choice] ?? preview.outcomes[.merge] else { return found }
            outcome = result
        }
        let memory = SyncMemory(turningOn: outcome, after: disk.memory, device: device, vendor: vendor,
                                joining: Array(reading.sets.values), reset: reading.reset, now: now())
        try save { $0.copies.append($0.lists) }
        try saveLists(outcome.lists)
        try save { $0.memory = memory }
        try write(memory.pages(besides: self.reading, kind: kind, now: now()))
        return found
    }

    // MARK: - The cycle

    /// - Parameter foreign: The answer when another library has turned up
    func cycle(_ trigger: SyncTrigger = .launch, answer: SyncHoldAnswer? = nil, foreign: SyncChoice? = nil, waits: Bool = true) throws {
        guard let memory = disk.memory else { return }
        let reading = self.reading
        let step = SyncCycle.run(memory: memory, lists: disk.lists, reading: reading, vendor: vendor, kind: kind, prefix: syncTestPrefix,
                                 trigger: trigger, foreignWaitIsOver: !waits, alfWasDeleted: alfWasDeleted, now: now(), answer: answer,
                                 newDevice: newDevice)
        lastHold = nil
        switch step {
        case .nothing:
            log.append("nothing")
        case .turnOff:
            log.append("off")
            turnOff()
        case .stop(let pause, let memory):
            log.append("stop \(pause.rawValue)")
            if pause == .unexplainedLoss { faults.append("unexplained loss") }
            try save { $0.memory = memory }
        case .hold(let hold, let memory):
            log.append("hold")
            lastHold = hold
            try save { $0.memory = memory }
        case .apply(let lists, let memory, let removes, let pages, let question):
            log.append("apply")
            try apply(lists, memory: memory, removes: removes)
            for key in memory.outdated(in: reading).flatMap({ $0.keys(prefix: syncTestPrefix) }) {
                setsDeleted.insert(String(key.dropLast(2)))
                cloud.set(nil, forKey: key)
                try saved()
            }
            try write(pages)
            try decide(question, answer: foreign)
        }
        checkSelection()
    }

    private func apply(_ lists: SyncLists, memory new: SyncMemory, removes: SyncChanges) throws {
        if savesMemoryFirst { try save { $0.memory = new } }
        if !lists.sameStored(as: disk.lists) {
            if removes.removesSomething { try save { $0.copies.append($0.lists) } }
            if !forgetsIncoming, !savesMemoryFirst { try save { $0.memory = $0.memory?.expecting(new) } }
            try saveLists(lists)
        }
        if disk.memory != new { try save { $0.memory = new } }
    }

    private func decide(_ question: SyncDecision?, answer: SyncChoice?) throws {
        let outcome: SyncOutcome
        switch question {
        case nil, .nothingFound, .needsNewerApp:
            return
        case .same(let result): outcome = result; log.append("foreign same")
        case .takeCloud(let result): outcome = result; log.append("foreign take")
        case .ask(let preview):
            log.append(preview.isIncomplete ? "foreign incomplete" : "foreign ask")
            guard let answer, let result = preview.outcomes[answer] ?? preview.outcomes[.merge] else { return }
            outcome = result
        }
        guard var memory = disk.memory else { return }
        let reading = self.reading
        memory.adopt(outcome, joining: reading.foreign(Set(memory.libraries)), now: now())
        try save { $0.copies.append($0.lists) }
        if !forgetsIncoming { try save { $0.memory = $0.memory?.expecting(memory) } }
        try saveLists(outcome.lists)
        try save { $0.memory = memory }
        try write(memory.pages(besides: reading, kind: kind, now: now()))
    }

    // MARK: - Saving

    private func saved() throws {
        saves += 1
        if let killAfter, saves >= killAfter {
            self.killAfter = nil
            log.append("killed")
            throw Killed()
        }
    }

    private func save(_ change: (inout Disk) -> Void) throws {
        change(&disk)
        try saved()
    }

    /// Two saves, like in the app
    private func saveLists(_ lists: SyncLists) throws {
        if !lists.samePresetsStored(as: disk.lists) {
            savesOfLists += 1
            try save { $0.lists.presets = lists.presets }
        }
        if !lists.sameFavoritesStored(as: disk.lists) {
            savesOfLists += 1
            try save { $0.lists.favorites = lists.favorites }
        }
    }

    private func write(_ pages: [Int: SyncPage]) throws {
        if !pages.isEmpty {
            given.formUnion(disk.memory?.retired ?? [])
            if given.contains(device) { faults.append("wrote under an old id") }
        }
        for (number, page) in pages.sorted(by: { $0.key < $1.key }) {
            cloud.set(try SyncPageCoder.data(page), forKey: SyncKey.page(number, of: device, prefix: syncTestPrefix))
            try saved()
        }
    }

    private func checkSelection() {
        let selected = disk.lists.presets.filter(\.isSelected).count
        if isOn, selected != (disk.lists.presets.isEmpty ? 0 : 1), log.last == "apply" { faults.append("\(selected) presets selected") }
    }
}

/// Random use of two or three devices, with everything going wrong that the store and the system can do.
@MainActor
struct SyncSimulation {
    struct Troubles: Sendable, CustomStringConvertible {
        var clocks = false
        var offAndOn = false
        var kills = false
        /// Lists that are emptied or lose entries, backups that are put back, copies of a device
        var damage = false

        var description: String {
            [clocks ? "clocks" : nil, offAndOn ? "off and on" : nil, kills ? "kills" : nil, damage ? "damage" : nil]
                .compactMap { $0 }.joined(separator: ", ")
        }
    }

    struct Result {
        var problems: [String] = []
        var checkedItems = 0
    }

    static func run(seed: Int, troubles: Troubles, choices: [SyncChoice] = [.merge], steps: Int = 40, traces: Bool = false) throws -> Result {
        var random = SyncRandom(seed)
        let account = FakeAccount()
        let clock = Clock()
        let count = Int.random(in: 2...3, using: &random)
        var offsets = [Double](repeating: 0, count: count)
        let day = 86_400.0

        var devices: [SimulatedDevice] = []
        for number in 0..<count {
            let presets = (0..<Int.random(in: 0...2, using: &random)).map { index in
                FeedPreset.sync("id\(number)-\(index)", ["Cars", "Trains", "Boats"].randomElement(using: &random).map { "\($0)\(index)" } ?? "",
                                videos: ["v\(number)\(index)"], collections: ["c\(number)\(index)"])
            }
            let favorites = (0..<Int.random(in: 0...3, using: &random)).map { "f\(number)-\($0)" }
            devices.append(SimulatedDevice("d\(number)", .of(presets, favorites: favorites), account: account, now: { clock.now }))
        }
        if traces { print("seed \(seed), troubles: \(troubles)") }
        // Items of which something can be said at the end
        var kept = Set(devices.flatMap { items($0.lists) })
        var deleted = Set<String>()
        var unclear = Set<String>()
        /// What devices knew after an answer about another library
        var answers: [(device: DeviceID, state: SyncState)] = []
        var snapshots: [(owner: Int, disk: SimulatedDevice.Disk)] = []
        var next = 0

        /// What every device has, printed when a single seed is repeated
        func trace(_ step: String) {
            guard traces else { return }
            print(step)
            for device in devices {
                print("   ", device.kind, device.isOn ? device.device : "off", items(device.lists).sorted().joined(separator: " "),
                      "| knows", items(device.disk.memory?.state.plainLists ?? .nothing).sorted().joined(separator: " "),
                      "|", device.lists.presets.map { "\($0.id)=\($0.name)" }.joined(separator: " "),
                      "|", device.log.suffix(2).joined(separator: ", "))
            }
        }
        /// What could be made from everything that has arrived in iCloud
        func sent() -> Set<String> {
            items(CloudReading(values: account.values, prefix: syncTestPrefix).sets.values.state.plainLists)
        }
        func choice() -> SyncChoice { choices.randomElement(using: &random) ?? .merge }
        func setClock(_ index: Int) { clock.offset = offsets[index] }
        /// The app may be killed, and is then started again later
        func use(_ device: SimulatedDevice, _ body: () throws -> Void) throws {
            if troubles.kills, random.chance(30) { device.killAfter = device.saves + Int.random(in: 1...8, using: &random) }
            do { try body() } catch is Killed {}
            device.killAfter = nil
        }
        // A device that is killed while it turns sync on is off with lists that contain both. Its next Merge brings things back.
        var startsAgain = false
        func start(_ device: SimulatedDevice) throws {
            defer { startsAgain = startsAgain || !device.isOn }
            try device.turnOn(choice())
        }

        for _ in 0..<steps {
            clock.base += 5
            let index = Int.random(in: 0..<count, using: &random)
            let device = devices[index]
            setClock(index)
            next += 1

            defer { trace("\(next): \(device.kind)") }
            guard device.isOn else {
                if random.chance(60) {
                    if random.chance(80) { device.cloud.receive(account.values.keys.sorted().filter { _ in random.chance(70) }) }
                    try use(device) { try start(device) }
                }
                continue
            }
            switch Int.random(in: 0..<100, using: &random) {
            case 0..<14:
                device.addFavorite("n\(next)")
                kept.insert("n\(next)")
            case 14..<22:
                guard let favorite = device.lists.favorites.randomElement(using: &random)?.identifier else { break }
                device.remove(.favorite(favorite))
                deleted.insert(favorite)
                // Another device has just answered with Merge to keep this one, and nobody here knows
                let seen = device.disk.memory?.state.favorites[favorite]?.presence
                if answers.contains(where: { answer in
                    (answer.state.favorites[favorite]?.presence.added[answer.device] ?? 0) > max(seen?.added[answer.device] ?? 0, seen?.removed[answer.device] ?? 0)
                }) { unclear.insert(favorite) }
                kept.remove(favorite)
            case 22..<30:
                guard let preset = device.lists.presets.randomElement(using: &random) else { break }
                device.edit(preset.id) {
                    $0.savedIdentifiers.append(.sync("w\(next)"))
                    $0.enabledCollections.append("k\(next)")
                }
                kept.formUnion(["w\(next)", "k\(next)"])
            case 30..<34:
                guard let preset = device.lists.presets.randomElement(using: &random), let video = preset.videoNames.randomElement(using: &random) else { break }
                device.remove(.video(video, preset: preset.id))
                kept.remove(video)
            case 34..<37:
                guard let preset = device.lists.presets.randomElement(using: &random) else { break }
                kept.subtract(preset.videoNames + preset.enabledCollections)
                // Also what the list has lost by damage, or was about to get when the app was killed
                for state in [device.disk.memory?.state, device.disk.memory?.incoming] {
                    guard let entry = state?.presets[preset.id] else { continue }
                    kept.subtract(Array(entry.videos.keys) + Array(entry.collections.keys))
                }
                device.remove(.preset(preset.id))
            case 37..<40:
                device.disk.lists.presets.append(.sync("new-\(next)", "New \(next)", videos: ["x\(next)"]))
                kept.insert("x\(next)")
            case 40..<43 where troubles.offAndOn:
                device.turnOff()
                if random.chance(50) { device.cloud.forget() }
            case 43..<46 where troubles.clocks:
                offsets[index] = [-day, 0, day, 365 * day].randomElement(using: &random) ?? 0
            case 46..<49 where troubles.damage:
                // Only what the device knows and what has left it can come back, whether sync stays on or not
                let known = items(device.disk.memory?.state.plainLists ?? .nothing)
                kept.subtract(items(device.lists).subtracting(known.intersection(sent())))
                if random.chance(50) { device.disk.lists = .nothing } else {
                    device.disk.lists.favorites.removeAll { _ in random.chance(50) }
                    device.edit(device.lists.presets.first?.id ?? "") { $0.savedIdentifiers = [] }
                }
            case 49..<52 where troubles.damage:
                snapshots.append((index, device.disk))
            case 52..<56 where troubles.damage:
                // A backup on a new phone, or on a second one. What had not left the device is lost, and deletions of that time come back.
                guard let old = snapshots.filter({ $0.owner == index && $0.disk.memory?.isOn == true }).randomElement(using: &random) else { break }
                let server = CloudReading(values: account.values, prefix: syncTestPrefix).sets.values.state
                kept.formIntersection(items(server.plainLists).union(devices.enumerated().filter { $0.offset != index }.flatMap { items($0.element.lists) }))
                // Favorites that the backup has and had not synced yet are new ones for everybody
                let unsynced = items(old.disk.lists).subtracting(old.disk.memory?.state.favorites.keys.map { $0 } ?? [])
                unclear.formUnion(unsynced)
                deleted = deleted.filter { server.isRemoved(.favorite($0)) }
                device.disk = old.disk
                device.vendor = "vendor-\(next)"
                if random.chance(50) { device.cloud.forget() }
            case 56..<60:
                device.cloud.forget(device.cloud.values().keys.sorted().filter { _ in random.chance(20) })
            default:
                // Any part of what the account has or had, in any order
                let keys = account.values.keys.sorted().filter { _ in random.chance(50) }
                device.cloud.receive(keys, age: random.chance(20) ? Int.random(in: 1...4, using: &random) : 0)
                let trigger: SyncTrigger = random.chance(50) ? .launch : .notice(keys: keys)
                let answer = choice()
                let steps = device.log.count
                try use(device) { try device.cycle(trigger, answer: .remove, foreign: answer, waits: false) }
                // Merge was answered while something was still shown that is deleted elsewhere. It says that it keeps everything.
                if device.log.dropFirst(steps).contains(where: { ["foreign ask", "foreign incomplete"].contains($0) }) {
                    let coming = device.disk.memory?.incoming ?? device.disk.memory?.state ?? SyncState()
                    unclear.formUnion(deleted.intersection(items(coming.plainLists)))
                    answers.append((device.device, coming))
                }
            }
        }

        // In the end everything arrives, and all devices are on
        func settle(_ rounds: Int) throws {
            for _ in 0..<rounds {
                for (index, device) in devices.enumerated() {
                    clock.base += 1
                    setClock(index)
                    device.cloud.receive()
                    if !device.isOn { try start(device) }
                    try device.cycle(.launch, answer: .remove, foreign: choice(), waits: false)
                    trace("end: \(device.kind)")
                }
            }
        }
        try settle(8)

        var result = Result()
        result.problems = devices.flatMap(\.faults)
        for device in devices {
            let present = items(device.lists)
            if choices == [.merge] {
                result.checkedItems += kept.count
                let lost = kept.subtracting(present)
                if !lost.isEmpty { result.problems.append("lost on \(device.kind): \(lost.sorted())") }
                // Merge brings deleted things back when sync was off in between
                let back = deleted.subtracting(unclear).intersection(present)
                if !troubles.offAndOn, !startsAgain, !back.isEmpty { result.problems.append("back on \(device.kind): \(back.sorted())") }
            }
            if !device.lists.sameContent(as: devices[0].lists) { result.problems.append("\(device.kind) differs") }
        }
        let before = devices.map { ($0.savesOfLists, $0.cloud.writes.count) }
        try settle(1)
        for (device, old) in zip(devices, before) where device.savesOfLists != old.0 || device.cloud.writes.count != old.1 {
            result.problems.append("\(device.kind) is not silent")
        }
        return result
    }

    private final class Clock {
        var base = syncTestDate
        var offset = 0.0
        var now: Date { base.addingTimeInterval(offset) }
    }

    /// Favorites, videos and collections. Each of them has a name of its own in a simulation.
    private static func items(_ lists: SyncLists) -> Set<String> {
        Set(lists.favorites.map(\.identifier) + lists.presets.flatMap { $0.videoNames + $0.enabledCollections })
    }
}
