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

    // MARK: - Old sets

    private func bytes() -> Int { account.values.values.reduce(0) { $0 + $1.count } }

    /// Every turning on makes a new set. Without cleaning up, this would fill iCloud for good.
    @Test
    func setsFromEarlierTurningsOn_areDeleted_onceTheNewOnesAreConfirmed() throws {
        // Arrange
        let (phone, pad) = try pair(sample)
        let padKeys = account.values.keys.filter { $0.contains(pad.device) }
        var old: [DeviceID] = []
        for _ in 0..<5 {
            old.append(phone.device)
            phone.turnOff()
            try phone.turnOn(.merge)
        }

        // Act and assert - the same launch proves nothing
        try phone.cycle(.timer)
        #expect(Set(CloudReading(values: account.values, prefix: syncTestPrefix).sets.keys) == Set(old + [phone.device, pad.device]))
        try phone.cycle(.launch)
        #expect(Set(CloudReading(values: account.values, prefix: syncTestPrefix).sets.keys) == [phone.device, pad.device])
        #expect(Set(padKeys).isSubset(of: account.values.keys))

        try settle(phone, pad)
        for device in [phone, pad] { #expect(device.lists.sameContent(as: sample)) }
        // What was deleted stays deleted, though the set that said so first is gone
        phone.remove(.favorite("f1"))
        try settle(phone, pad)
        for device in [phone, pad] { #expect(device.lists.favoriteNames == ["f2"]) }
    }

    /// An old set that says more than the present pages is needed.
    @Test
    func anOldSetWithSomethingNew_stays() throws {
        let phone = device("phone", sample)
        try phone.turnOn(.merge)
        let old = phone.device
        phone.turnOff()
        var state = SyncState.started(.of(favorites: ["only here"]), device: "elsewher")
        state.join(CloudReading(values: account.values, prefix: syncTestPrefix).sets.values.state)
        phone.cloud.forget()
        try phone.turnOn(.merge)
        for (key, value) in try DeviceSet(old, state, libraries: phone.disk.memory?.libraries).values() { account.store(value, forKey: key) }

        phone.cloud.receive()
        try phone.cycle()
        #expect(phone.setsDeleted == [])
        #expect(phone.lists.favoriteNames.contains("only here"))

        // Now the present pages say it too
        try phone.cycle()
        #expect(phone.setsDeleted == [syncTestPrefix + old])
        #expect(CloudReading(values: account.values, prefix: syncTestPrefix).sets.values.state.hasFavorite("only here"))
    }

    /// The phone that a backup came from may still be in use.
    @Test
    func theSetOfADeviceThatABackupCameFrom_isNeverDeleted() throws {
        let (phone, pad) = try pair(sample)
        let restored = device("new")
        restored.disk = phone.disk
        restored.cloud.receive()
        for _ in 0..<3 { try restored.cycle() }
        #expect(restored.device != phone.device)
        #expect(account.values.keys.contains { $0.contains(phone.device) })
        #expect(restored.setsDeleted == [])
        try settle(phone, pad, restored)
        #expect(phone.disk.memory?.retired == [])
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
        if two != .useDevice { #expect(phone.lists.favoriteNames.contains("f1")) }
        if one != .useDevice { #expect(phone.lists.favoriteNames.contains("f2")) }
        if one != .useDevice, two != .useDevice {
            #expect(Set(phone.lists.presets.flatMap(\.videoNames)) == ["1", "2", SyncSeed.alfVideo])
        }
    }

    /// The app is killed after any save of an answer. Then the answer counts, or the question is asked again as if nothing had been said.
    @Test(arguments: 1...12)
    func aKillInAnAnswer_doesNotMixItWithTheNextOne(save: Int) throws {
        // Arrange - "Use This iPhone" changes an id here, so the lists are saved
        let phone = device("phone", .of([.sync("b", "Cars", videos: ["v1"], selected: true)], favorites: ["f1"]))
        let pad = device("pad", .of([.sync("a", "Cars", videos: ["v2"])], favorites: ["f1", "f3"]))
        try phone.turnOn(.merge)
        try pad.turnOn(.merge)
        phone.cloud.receive()

        // Act
        phone.killAfter = phone.saves + save
        _ = try? phone.cycle(foreign: .useDevice)
        phone.killAfter = nil
        let isAnswered = phone.disk.memory?.incoming != nil || phone.disk.memory?.libraries.count == 2
        try phone.cycle(foreign: .merge)
        try settle(phone, pad)

        // Assert
        for device in [phone, pad] {
            #expect(device.lists.favoriteNames == (isAnswered ? ["f1"] : ["f1", "f3"]))
            #expect(device.lists.presets.map { Set($0.videoNames) } == [isAnswered ? ["v1"] : ["v1", "v2"]])
        }
    }

    /// Merging gives one of two presets of the same name another id. That is no removal, on whatever device the ids are the larger ones.
    @Test(arguments: [("a", "z"), ("z", "a")])
    func presetsThatAnotherDeviceHasJoined_areNotHeldAsRemoved(phoneID: String, padID: String) throws {
        // Arrange - enough videos for the guard to look at them
        func lists(_ id: String, _ video: String) -> SyncLists {
            .of(["Cars", "Trains", "Boats"].map { .sync("\(id)-\($0)", $0, videos: (0..<12).map { "\(video)\($0)" }, selected: $0 == "Cars") })
        }
        let (phone, pad) = (device("phone", lists(phoneID, "v")), device("pad", lists(padID, "w")))
        try phone.turnOn(.merge)
        try pad.turnOn(.merge)
        pad.cloud.receive()
        try pad.cycle(foreign: .merge)

        // Act
        phone.cloud.receive()
        try phone.cycle()

        // Assert
        #expect(phone.log.last == "apply")
        try settle(phone, pad)
        for device in [phone, pad] {
            #expect(device.lists.presets.map(\.name).sorted() == ["Boats", "Cars", "Trains"])
            #expect(device.lists.presets.allSatisfy { $0.videoNames.count == 24 })
            #expect(device.lists.presets.first(where: \.isSelected)?.name == "Cars")
        }
    }

    /// A preset that is deleted is no joined one, only because another one has its name.
    @Test
    func aDeletedPreset_isNotTakenForAJoinedOne() throws {
        let (phone, pad) = try pair(.of([.sync("p", "New", videos: ["1", "2"]), .sync("q", "New", videos: ["1"]), .sync("r", "New")]))
        pad.remove(.preset("p"))
        pad.remove(.preset("r"))
        try pad.cycle()
        phone.cloud.receive()
        try phone.cycle()
        #expect(phone.lastHold?.removes.presetsRemoved == ["New", "New"])
        #expect(phone.lastHold?.removes.presetsJoined == [])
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

    /// Videos were taken out of a preset, then it was deleted, and both arrive together.
    @Test
    func keepThem_alsoBringsBackWhatHadLeftADeletedPreset() throws {
        let (phone, pad) = try pair(.of([.sync("p", "Cars", videos: ["1", "2", "3"], collections: ["c", "d"], selected: true), .sync("q", "Trains", videos: ["4"])]))
        let before = phone.lists
        for removal in [SyncRemoval.video("1", preset: "p"), .video("2", preset: "p"), .collection("c", preset: "p"), .preset("p"), .preset("q")] {
            pad.remove(removal)
        }
        try pad.cycle()
        phone.cloud.receive()
        try phone.cycle()
        #expect(phone.log.last == "hold")

        try phone.cycle(answer: .keep)
        try settle(phone, pad)

        for device in [phone, pad] { #expect(device.lists.sameContent(as: before)) }
    }

    /// What a cycle has removed before it was killed counts too.
    @Test(arguments: 1...4)
    func theGuard_remembersWhatAKilledCycleRemoved(save: Int) throws {
        // Arrange
        let (phone, pad) = try pair(.of(favorites: (0..<20).map { "item-\($0)" }))
        for number in 0..<10 { pad.remove(.favorite("item-\(number)")) }
        try pad.cycle()
        phone.cloud.receive()
        phone.killAfter = phone.saves + save
        _ = try? phone.cycle()
        phone.killAfter = nil

        // Act
        for number in 10..<19 { pad.remove(.favorite("item-\(number)")) }
        try pad.cycle()
        phone.cloud.receive()
        try phone.cycle()

        // Assert
        #expect(phone.log.last == "hold")
        #expect(phone.lists.favorites.count >= 10)
        let held = try #require(phone.lastHold)
        #expect(held.removes.favoritesRemoved + held.already.count == 19)
        try phone.cycle(answer: .keep)
        #expect(phone.lists.favorites.count == 20)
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
