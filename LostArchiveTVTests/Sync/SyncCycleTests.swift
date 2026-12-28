import Foundation
import Testing
@testable import LATV

/// Single situations, carried out by `SimulatedDevice` in the order that the app has to follow.
@MainActor
struct SyncCycleTests {
    private let account = FakeAccount()
    private let clock = Clock()

    private final class Clock {
        var now = syncTestDate
    }

    private func device(_ kind: String, _ lists: SyncLists = .nothing) -> SimulatedDevice {
        SimulatedDevice(kind, lists, account: account) { [clock] in clock.now }
    }

    private func settle(_ devices: SimulatedDevice..., rounds: Int = 4) throws {
        for _ in 0..<rounds {
            for device in devices {
                clock.now += 1
                device.cloud.receive()
                try device.cycle()
            }
        }
    }

    /// Two devices with the same lists and sync on
    private func pair(_ lists: SyncLists) throws -> (phone: SimulatedDevice, pad: SimulatedDevice) {
        let (phone, pad) = (device("phone", lists), device("pad"))
        try phone.turnOn(.merge)
        pad.cloud.receive()
        #expect(try pad.turnOn() == "take")
        try settle(phone, pad)
        #expect(pad.lists.sameContent(as: phone.lists))
        return (phone, pad)
    }

    private func key(_ item: String, of device: SimulatedDevice) -> String {
        SyncKey.page(SyncState.page(of: item), of: device.device, prefix: syncTestPrefix)
    }

    private let sample = SyncLists.of([.sync("p", "Cars", videos: ["x"], collections: ["c"], selected: true), .sync("q", "Trains", videos: ["y"])], favorites: ["f1", "f2"])

    // MARK: - Ordinary use

    @Test
    func changes_reachTheOtherDevice_andThenItIsSilent() throws {
        // Arrange
        let (phone, pad) = try pair(sample)

        // Act
        phone.addFavorite("f3")
        phone.remove(.favorite("f1"))
        phone.remove(.video("x", preset: "p"))
        phone.remove(.collection("c", preset: "p"))
        pad.edit("q") { $0.name = "Railways"; $0.savedIdentifiers.append(.sync("z")) }
        try settle(phone, pad)

        // Assert
        for device in [phone, pad] {
            #expect(device.lists.favoriteNames == ["f2", "f3"])
            #expect(device.lists.preset("p")?.videoNames == [])
            #expect(device.lists.preset("p")?.enabledCollections == [])
            #expect(device.lists.preset("q")?.name == "Railways")
            #expect(device.lists.preset("q")?.videoNames == ["y", "z"])
        }
        let before = [phone, pad].map { [$0.savesOfLists, $0.saves, $0.cloud.writes.count] }
        try settle(phone, pad)
        #expect([phone, pad].map { [$0.savesOfLists, $0.saves, $0.cloud.writes.count] } == before)
    }

    @Test
    func deviceWritesOnlyItsOwnKeys() throws {
        let (phone, pad) = try pair(sample)
        phone.addFavorite("f3")
        try settle(phone, pad)
        for device in [phone, pad] {
            #expect(device.cloud.writes.allSatisfy { $0.hasPrefix(syncTestPrefix + device.device + ".") })
        }
    }

    /// Lists that shrink by a fault are no decision of the user.
    @Test
    func listsThatLoseItemsByThemselves_getThemBack() throws {
        let (phone, pad) = try pair(sample)
        let before = phone.lists
        phone.disk.lists = .nothing
        try settle(phone, pad)
        #expect(phone.lists.sameContent(as: before))
        #expect(pad.lists.sameContent(as: before))
    }

    @Test
    func aStoreThatShowsNothingOrOldThings_removesNothing() throws {
        // Arrange
        let (phone, pad) = try pair(sample)
        phone.addFavorite("f3")
        try settle(phone, pad)
        let (lists, saves) = (phone.lists, phone.savesOfLists)

        // Act and assert
        phone.cloud.receive(age: 5)
        try phone.cycle()
        #expect(phone.lists.sameStored(as: lists))
        phone.cloud.receive()
        for name in ["f1", "f2", "f3", "p", "q"] { phone.cloud.damage(key(name, of: pad)) }
        try phone.cycle()
        #expect(phone.lists.sameStored(as: lists))
        phone.cloud.forget()
        try phone.cycle()
        #expect(phone.log.last == "stop waiting")
        #expect(phone.lists.sameStored(as: lists))
        #expect(phone.savesOfLists == saves)
    }

    // MARK: - Stops

    @Test
    func whileNothingOfTheLibraryIsVisible_itWaits_andGoesOnByItself() throws {
        let (phone, pad) = try pair(sample)
        phone.cloud.forget()
        let writes = phone.cloud.writes.count
        phone.addFavorite("f3")
        try phone.cycle()
        try phone.cycle(.user)
        #expect(phone.disk.memory?.pause == .waiting)
        #expect(phone.cloud.writes.count == writes)

        try settle(phone, pad)
        #expect(phone.disk.memory?.pause == nil)
        #expect(pad.lists.favoriteNames == ["f1", "f2", "f3"])
    }

    @Test
    func anotherAccount_isNeverJoined_andComingBackGoesOn() throws {
        // Arrange - somebody else's account
        let (phone, pad) = try pair(sample)
        let before = phone.lists
        let foreignAccount = FakeAccount()
        let stranger = SimulatedDevice("else", .of(favorites: ["theirs"]), account: foreignAccount) { [clock] in clock.now }
        try stranger.turnOn(.merge)

        // Act - the system replaces what is in the store
        phone.cloud.download(from: foreignAccount, reason: .account)
        phone.disk.memory?.pause = .account
        for trigger in [SyncTrigger.launch, .user, .notice(keys: stranger.cloud.values().keys.sorted()), .checkAccount] { try phone.cycle(trigger) }

        // Assert
        #expect(phone.lists.sameStored(as: before))
        #expect(phone.disk.memory?.pause == .account)
        #expect(foreignAccount.values.keys.allSatisfy { $0.contains(stranger.device) })

        // Back again: only word from the server about the own library counts, or the user's check
        phone.cloud.download(from: account, reason: .account)
        try phone.cycle(.launch)
        #expect(phone.disk.memory?.pause == .account)
        try phone.cycle(.notice(keys: [key("f1", of: pad)]))
        #expect(phone.disk.memory?.pause == nil)
        phone.disk.memory?.pause = .account
        try phone.cycle(.checkAccount)
        #expect(phone.disk.memory?.pause == nil)
    }

    @Test
    func aNewerApp_stopsWithoutWriting() throws {
        let (phone, _) = try pair(sample)
        account.store(Data([2, 0]), forKey: "t1.newerdev.0")
        phone.cloud.receive()
        phone.addFavorite("f3")
        let (disk, writes) = (phone.disk, phone.cloud.writes.count)
        try phone.cycle()
        #expect(phone.log.last == "stop needsNewerApp")
        #expect(phone.disk.memory == disk.memory)
        #expect(phone.cloud.writes.count == writes)
    }

    @Test
    func aReset_turnsSyncOff_andItCanBeTurnedOnAgain() throws {
        // Arrange
        let (phone, _) = try pair(sample)
        let before = phone.lists
        for key in account.values.keys { account.store(nil, forKey: key) }
        account.store(Data("new-reset".utf8), forKey: SyncKey.reset(prefix: syncTestPrefix))
        phone.cloud.download()

        // Act and assert
        try phone.cycle()
        #expect(!phone.isOn)
        #expect(phone.lists.sameStored(as: before))
        #expect(account.values.count == 1)
        try phone.turnOn(.merge)
        try phone.cycle()
        #expect(phone.isOn)
        #expect(phone.log.last == "apply")
    }

    @Test
    func aLossWithoutAMark_isFound() throws {
        let state = SyncState.started(sample, device: "device00")
        #expect(SyncCycle.unexplainedLosses(from: sample, to: sample, state: state) == 0)

        var less = sample
        less.favorites.removeFirst()
        less.presets.removeLast()
        less.presets[0].savedIdentifiers = []
        less.presets[0].enabledCollections = []
        #expect(SyncCycle.unexplainedLosses(from: sample, to: less, state: state) == 4)

        var marked = state
        for removal in SyncChanges(from: sample, to: less).removals { marked.remove(removal) }
        #expect(SyncCycle.unexplainedLosses(from: sample, to: less, state: marked) == 0)
        #expect(SyncCycle.unexplainedLosses(from: sample, to: less, state: SyncState()) == 4)
    }

    @Test
    func afterAnUnexplainedLoss_nothingHappensUntilTheUserSaysSo() throws {
        let (phone, _) = try pair(sample)
        phone.disk.memory?.pause = .unexplainedLoss
        guard let memory = phone.disk.memory else { return }
        for trigger in [SyncTrigger.launch, .user, .checkAccount] {
            guard case .stop(.unexplainedLoss, _) = SyncCycle.run(
                memory: memory, lists: phone.lists, reading: phone.reading, vendor: phone.vendor, kind: "iPhone", prefix: syncTestPrefix,
                trigger: trigger, foreignWaitIsOver: true, alfWasDeleted: false, now: clock.now, newDevice: SyncKey.newDevice
            ) else { Issue.record("Went on"); continue }
        }
    }

    // MARK: - Device ids and own pages

    @Test
    func aRestoredBackup_getsANewID_andIsNotPaused() throws {
        // Arrange - a backup, then more changes
        let (phone, pad) = try pair(sample)
        let backup = phone.disk
        let oldID = phone.device
        phone.addFavorite("late")
        phone.remove(.favorite("f1"))
        try phone.cycle()

        // Act - on a new phone, whose store is empty at first
        let restored = device("new")
        restored.disk = backup
        try restored.cycle()
        #expect(restored.log.last == "apply")
        #expect(restored.device != oldID)
        #expect(restored.disk.memory?.retired.contains(oldID) == true)
        try settle(phone, pad, restored)

        // Assert - nothing that came after the backup is lost or undone
        for device in [phone, pad, restored] { #expect(device.lists.favoriteNames == ["f2", "late"]) }
    }

    @Test
    func aMissingOwnPage_isNotWrittenOver() throws {
        // Arrange - an older state of the same device, which sees all of its pages but one
        let (phone, pad) = try pair(sample)
        let old = phone.disk
        #expect(old.memory?.hasPublished == true)
        let oldID = phone.device
        phone.addFavorite("late")
        try phone.cycle()
        let page = key("late", of: phone)
        let newest = account.values[page]
        phone.disk = old
        phone.cloud.forget([page])

        // Act
        try phone.cycle()

        // Assert
        #expect(phone.device != oldID)
        #expect(account.values[page] == newest)
        try settle(phone, pad)
        #expect(phone.lists.favoriteNames == ["f1", "f2", "late"])
    }

    /// The first download can replace what was written before it.
    @Test
    func pagesThatWereNeverConfirmed_areWrittenAgain() throws {
        let phone = device("phone", sample)
        phone.cloud.isOnline = false
        try phone.turnOn(.merge)
        let id = phone.device
        phone.cloud.download()
        try phone.cycle(.initialDownload)
        #expect(phone.device == id)
        #expect(phone.disk.memory?.pause == nil)
        #expect(phone.cloud.values().count == 8)
        #expect(phone.reading.sets[id]?.isComplete == true)
    }

    @Test
    func turningOffAndOn_usesANewID_andAsksAboutDifferences() throws {
        // Arrange
        let (phone, pad) = try pair(sample)
        let oldID = phone.device
        phone.turnOff()
        #expect(phone.lists.sameContent(as: sample))
        pad.remove(.favorite("f1"))
        pad.remove(.preset("q"))
        try pad.cycle()

        // Act and assert
        phone.cloud.receive()
        #expect(try phone.turnOn() == "ask")
        #expect(!phone.isOn)
        try phone.turnOn(.merge)
        #expect(phone.device != oldID)
        try settle(phone, pad)
        for device in [phone, pad] { #expect(device.lists.sameContent(as: sample)) }
    }

    /// Marks from before it was turned off must not reach what the user keeps now, whatever the clocks say.
    @Test
    func oldMarks_doNotReachWhatAnAnswerHasKept() throws {
        // Arrange - the clock of the phone was a day ahead
        let (phone, pad) = (device("phone", .of(favorites: ["f1", "f9"])), device("pad", .of(favorites: ["f2"])))
        clock.now += 86_400
        try phone.turnOn(.merge)
        clock.now -= 86_400
        pad.cloud.receive()
        try pad.turnOn(.merge)
        phone.cloud.receive()
        try phone.cycle()
        pad.remove(.favorite("f1"))
        pad.remove(.favorite("f9"))
        try pad.cycle()

        // Act - the phone starts again before anything has arrived
        phone.turnOff()
        phone.cloud.forget()
        #expect(try phone.turnOn(.merge) == "nothing")
        pad.cloud.receive()
        try pad.cycle(foreign: .merge)
        try settle(phone, pad)

        // Assert
        for device in [phone, pad] { #expect(device.lists.favoriteNames == ["f1", "f2", "f9"]) }
    }

    // MARK: - Other libraries

    @Test
    func dataThatArrivesAfterTheStart_isAskedAbout() throws {
        // Arrange - both found nothing and started
        let (phone, pad) = (device("phone", .of([.sync("a", "Trains", videos: ["1"])], favorites: ["f1"])), device("pad", .of([.sync("b", "Trains", videos: ["2"])], favorites: ["f2"])))
        try phone.turnOn(.merge)
        try pad.turnOn(.merge)
        let before = phone.lists

        // Act and assert - a part first
        phone.cloud.receive(Array(account.values.keys.filter { $0.contains(pad.device) }.prefix(5)))
        try phone.cycle()
        #expect(phone.log.last == "apply")
        try phone.cycle(waits: false)
        #expect(phone.log.last == "foreign incomplete")
        phone.cloud.receive()
        try phone.cycle()
        #expect(phone.log.last == "foreign ask")
        #expect(phone.lists.sameStored(as: before))

        // One answer is enough for both
        try phone.cycle(foreign: .merge)
        try settle(phone, pad)
        for device in [phone, pad] {
            #expect(device.lists.favoriteNames == ["f1", "f2"])
            #expect(device.lists.presets.map { Set($0.videoNames) } == [["1", "2"]])
            #expect(device.log.last == "apply")
        }
    }

    @Test
    func useCloudWhileOn_staysAsChosen_onAllDevices() throws {
        let (phone, tablet) = try pair(.of([.sync("a", "Cars", videos: ["1"])], favorites: ["f1"]))
        let pad = device("other", .of([.sync("b", "Trains", videos: ["2"])], favorites: ["f2"]))
        try pad.turnOn(.merge)
        phone.cloud.receive()
        try phone.cycle(foreign: .useCloud)
        try settle(phone, tablet, pad, rounds: 1)
        // The tablet had more than half to lose
        _ = try? tablet.cycle(answer: .remove)
        try settle(phone, tablet, pad)
        for device in [phone, tablet, pad] {
            #expect(device.lists.favoriteNames == ["f2"])
            #expect(device.lists.presets.map(\.id) == ["b"])
        }
    }

    /// All nine pairs of answers of two devices that answer before they see each other's answer
    @Test(arguments: SyncChoice.allCases, SyncChoice.allCases)
    func bothAnswerAtOnce_andEndEqual(one: SyncChoice, two: SyncChoice) throws {
        let (phone, pad) = (device("phone", .of([.sync("a", "Trains", videos: ["1"]), .alf("r1")], favorites: ["f1", "both"])),
                            device("pad", .of([.sync("b", "Trains", videos: ["2"]), .alf("r2")], favorites: ["f2", "both"])))
        try phone.turnOn(.merge)
        try pad.turnOn(.merge)
        phone.cloud.receive()
        pad.cloud.receive()
        phone.cloud.isOnline = false
        try phone.cycle(foreign: one)
        try pad.cycle(foreign: two)
        phone.cloud.send()
        phone.cloud.isOnline = true
        try settle(phone, pad)
        #expect(phone.lists.sameContent(as: pad.lists))
        #expect(phone.lists.favoriteNames.contains("both"))
        #expect(phone.lists.named("ALF").count == 1)
        #expect(phone.faults == [] && pad.faults == [])
        // What only one has goes only when somebody has chosen that
        if one != .useCloud, two != .useDevice { #expect(phone.lists.favoriteNames.contains("f1")) }
        if two != .useCloud, one != .useDevice { #expect(phone.lists.favoriteNames.contains("f2")) }
    }

    // MARK: - Large removals

    private var large: SyncLists {
        .of((0..<6).map { .sync("preset-\($0)", "N\($0)", videos: ["v\($0)"]) }, favorites: (0..<50).map { "item-\($0)" })
    }

    private func removeMuch(_ pad: SimulatedDevice) throws {
        for number in 0..<40 { pad.remove(.favorite("item-\(number)")) }
        for number in 0..<5 { pad.remove(.preset("preset-\(number)")) }
        try pad.cycle()
    }

    @Test
    func aLargeRemoval_isHeld_andKeepThemBringsEverythingBack() throws {
        // Arrange
        let (phone, pad) = try pair(large)
        try removeMuch(pad)
        phone.cloud.receive()
        let before = phone.lists

        // Act and assert
        try phone.cycle()
        #expect(phone.log.last == "hold")
        #expect(phone.lists.sameStored(as: before))
        #expect(phone.lastHold?.removes.favoritesRemoved == 40)
        #expect(phone.lastHold?.removes.presetsRemoved.count == 5)
        #expect(phone.lastHold?.already == [])
        #expect(phone.lastHold?.from == ["pad"])

        try phone.cycle(answer: .keep)
        try settle(phone, pad)
        for device in [phone, pad] { #expect(device.lists.sameContent(as: before)) }
    }

    /// The pieces of one removal count together, in whatever order they come.
    @Test(arguments: 0..<5)
    func aLargeRemoval_isHeldWhenItComesInPieces(seed: Int) throws {
        // Arrange
        let (phone, pad) = try pair(large)
        let before = phone.lists
        try removeMuch(pad)
        var random = SyncRandom(seed)

        // Act
        for page in (0..<8).shuffled(using: &random) {
            phone.cloud.receive([SyncKey.page(page, of: pad.device, prefix: syncTestPrefix)])
            try phone.cycle()
        }

        // Assert - at most half has gone, and it can come back
        #expect(phone.log.last == "hold")
        #expect(phone.lists.presets.count >= 3)
        #expect(phone.lists.favorites.count >= 25)
        #expect(phone.lists.favorites.count < 50)
        #expect(phone.lastHold?.already.isEmpty == false)
        try phone.cycle(answer: .keep)
        try settle(phone, pad)
        for device in [phone, pad] { #expect(device.lists.sameContent(as: before)) }
    }

    @Test
    func aLargeRemoval_isCarriedOutWhenTheUserAgrees() throws {
        let (phone, pad) = try pair(large)
        try removeMuch(pad)
        phone.cloud.receive()
        try phone.cycle()
        let copies = phone.disk.copies.count
        try phone.cycle(answer: .remove)
        #expect(phone.lists.sameContent(as: pad.lists))
        #expect(phone.disk.copies.count == copies + 1)
        try settle(phone, pad)
        #expect(phone.lists.favorites.count == 10)
    }

    @Test
    func theGuard_countsVideosOfAPreset_andSmallListsAreFree() {
        let lists = SyncLists.of([.sync("p", "Big", videos: (0..<18).map { "v\($0)" }), .sync("q", "Small", videos: ["a"])], favorites: ["f1", "f2"])
        let window = SyncWindow(lists: lists, now: syncTestDate)
        func without(_ change: (inout SyncLists) -> Void) -> SyncChanges {
            var less = lists
            change(&less)
            return SyncChanges(from: lists, to: less)
        }
        #expect(SyncCycle.isLarge(without { $0.presets[0].savedIdentifiers.removeFirst(10) }, in: window))
        #expect(!SyncCycle.isLarge(without { $0.presets[0].savedIdentifiers.removeFirst(9) }, in: window))
        #expect(!SyncCycle.isLarge(without { $0.presets.removeFirst() }, in: window))
        #expect(SyncCycle.isLarge(without { $0.presets = [] }, in: window))
        #expect(!SyncCycle.isLarge(without { $0.favorites = [] }, in: window))
        var full = window
        full.removed = (0..<10).map { .video("v\($0)", preset: "p") }
        #expect(!SyncCycle.isLarge(without { _ in }, in: full))
    }

    @Test
    func theWindow_startsAgainAfterADay() throws {
        let (phone, pad) = try pair(.of(favorites: (0..<30).map { "item-\($0)" }))
        for number in 0..<14 { pad.remove(.favorite("item-\(number)")) }
        try settle(pad, phone)
        #expect(phone.lists.favorites.count == 16)
        clock.now += 86_500
        for number in 14..<20 { pad.remove(.favorite("item-\(number)")) }
        try settle(pad, phone)
        #expect(phone.log.last == "apply")
        #expect(phone.lists.favorites.count == 10)
    }

    // MARK: - Kills

    /// Something new arrives, the app is killed after any save, and then it is deleted elsewhere. It has to stay deleted.
    @Test(arguments: 1...12)
    func aKillInTheCycle_changesNothing(save: Int) throws {
        // Arrange
        let (phone, pad) = try pair(sample)
        phone.addFavorite("new")
        phone.edit("p") { $0.savedIdentifiers.append(.sync("new-video")) }
        phone.remove(.favorite("f1"))
        try phone.cycle()

        // Act
        pad.cloud.receive()
        pad.killAfter = pad.saves + save
        _ = try? pad.cycle()
        pad.killAfter = nil
        phone.remove(.favorite("new"))
        phone.remove(.video("new-video", preset: "p"))
        try phone.cycle()
        try settle(pad, phone)

        // Assert
        for device in [phone, pad] {
            #expect(device.lists.favoriteNames == ["f2"])
            #expect(device.lists.preset("p")?.videoNames == ["x"])
        }
    }

    /// The lists are saved, the memory is not, and then the user deletes what has just arrived.
    @Test
    func aDeletionRightAfterAKill_counts() throws {
        let (phone, pad) = try pair(sample)
        phone.addFavorite("new")
        try phone.cycle()
        pad.cloud.receive()
        // The first save is what the cycle is bringing, the second one the favorites
        pad.killAfter = pad.saves + 2
        #expect(throws: Killed.self) { try pad.cycle() }
        #expect(pad.lists.favoriteNames.contains("new"))
        pad.remove(.favorite("new"))
        try settle(pad, phone)
        for device in [phone, pad] { #expect(device.lists.favoriteNames == ["f1", "f2"]) }
    }

    @Test(arguments: 1...14)
    func aKillWhileTurningOn_losesNothing(save: Int) throws {
        let phone = device("phone", sample)
        try phone.turnOn(.merge)
        let pad = device("pad", .of([.sync("r", "Boats", videos: ["w"])], favorites: ["f7"]))
        pad.cloud.receive()
        pad.killAfter = save
        _ = try? pad.turnOn(.merge)
        pad.killAfter = nil
        #expect(pad.lists.favoriteNames.contains("f7") && pad.lists.named("Boats").count == 1)
        if !pad.isOn { try pad.turnOn(.merge) }
        try settle(pad, phone)
        for device in [phone, pad] {
            #expect(device.lists.favoriteNames == ["f1", "f2", "f7"])
            #expect(Set(device.lists.presets.map(\.name)) == ["Cars", "Trains", "Boats"])
        }
    }

    @Test
    func beforeSomethingIsRemoved_thereIsACopy() throws {
        let (phone, pad) = try pair(sample)
        let before = phone.lists
        pad.remove(.favorite("f1"))
        try pad.cycle()
        phone.cloud.receive()
        try phone.cycle()
        #expect(phone.lists.favoriteNames == ["f2"])
        #expect(phone.disk.copies.last?.sameStored(as: before) == true)
    }

    /// A deleted ALF does not come back from the seed of a device that was added later.
    @Test
    func aDeletedALF_staysDeleted() throws {
        let (phone, pad) = try pair(.of([.alf("r"), .sync("p", "Cars", videos: ["x"])], favorites: ["f"]))
        #expect(phone.lists.preset(SyncSeed.alfID) != nil)
        phone.remove(.preset(SyncSeed.alfID))
        try settle(phone, pad)
        pad.disk.lists.presets.append(.alf(SyncSeed.alfID))
        try settle(pad, phone)
        #expect(phone.lists.named("ALF").isEmpty && pad.lists.named("ALF").isEmpty)
    }
}
