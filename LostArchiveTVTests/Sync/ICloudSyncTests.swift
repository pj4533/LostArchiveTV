import Combine
import Foundation
import Testing
@testable import LATV

/// Sync with the real stores of the app. Only iCloud is a stand-in.
@MainActor
struct ICloudSyncTests {
    private let account = FakeAccount()

    private var phoneLists: SyncLists {
        .of([.sync("p1", "Cars", videos: ["v1"], collections: ["c1"], selected: true), .sync("p2", "Trains", videos: ["v2"])],
            dated: ["f1", "f2", "both"])
    }

    private var padLists: SyncLists {
        .of([.sync("q1", "Cars", videos: ["w1"], selected: true), .sync("q2", "Boats", videos: ["w2"])], dated: ["g1", "both"])
    }

    private func phone(_ lists: SyncLists? = nil, timing: ICloudSync.Timing = SyncedApp.quick) throws -> SyncedApp {
        try SyncedApp("iPhone", lists ?? phoneLists, account: account, timing: timing)
    }

    private func pad(_ lists: SyncLists? = nil, timing: ICloudSync.Timing = SyncedApp.quick) throws -> SyncedApp {
        try SyncedApp("iPad", lists ?? padLists, account: account, timing: timing)
    }

    /// Both with sync on, merged and at rest
    private func pair() async throws -> (phone: SyncedApp, pad: SyncedApp) {
        let pad = try pad(), phone = try phone()
        try await pad.startAlone()
        try await phone.join()
        exchange(pad, phone)
        #expect(phone.lists.sameContent(as: pad.lists))
        return (phone, pad)
    }

    // MARK: - Off

    @Test
    func whileOff_nothingTouchesICloudOrWritesAFile() async throws {
        let phone = try phone()

        phone.sync.sceneIsActive()
        phone.heart("new")
        phone.unheart("f1")
        phone.preferences.deletePreset(withId: "p1")
        phone.preferences.setCollections(on: ["c2"], off: [], inPreset: "p2")
        phone.sync.sceneIsLeaving()
        phone.sync.syncNow()
        await always("Nothing happens later either", for: 0.2) { phone.cloudsMade == 0 }

        #expect(!FileManager.default.fileExists(atPath: phone.folder.path))
        #expect(phone.sync.status == .off)
        #expect(!phone.sync.needsAttention)
        #expect(phone.lists.favoriteNames == ["both", "f2", "new"])
    }

    // MARK: - Turning on

    @Test(arguments: ["nothing", "question", "incomplete"])
    func untilTheUserAnswers_nothingIsChangedAnywhere(found: String) async throws {
        // Arrange
        if found != "nothing" { try await pad().startAlone() }
        let phone = try phone()
        if found == "question" { phone.cloud.receive() }
        if found == "incomplete" { phone.cloud.receive(Array(account.values.keys.sorted().prefix(5))) }
        let before = phone.disk

        // Act
        await phone.turnOn()
        #expect(phone.asks == ["nothing": .nothingFound, "question": .question, "incomplete": .incomplete][found])
        phone.sync.sceneIsLeaving()
        phone.sync.cancelOffer()

        // Assert
        #expect(phone.disk.presets == before.presets)
        #expect(phone.disk.favorites == before.favorites)
        #expect(phone.disk.files.isEmpty)
        #expect(phone.cloud.writes.isEmpty)
        #expect(phone.sync.status == .off)
        #expect(phone.asks == .nothing)
    }

    @Test
    func startingAlone_writesAllPagesAndKeepsACopy() async throws {
        let phone = try phone()
        let before = phone.disk

        try await phone.startAlone()

        #expect(account.values.count == SyncState.pageCount)
        #expect(phone.disk.presets == before.presets)
        #expect(phone.disk.favorites == before.favorites)
        let copy = try #require(phone.copies.first)
        #expect(copy.kind == .first)
        #expect(copy.presets == before.presets)
        #expect(copy.favorites == before.favorites)
    }

    @Test
    func merging_keepsEverythingFromBoth() async throws {
        let pad = try pad(), phone = try phone()
        try await pad.startAlone()

        try await phone.join(.merge)
        pad.receiveAndCycle()

        for app in [phone, pad] {
            #expect(app.lists.favoriteNames == ["both", "f1", "f2", "g1"])
            #expect(Set(app.lists.presets.map(\.name)) == ["Cars", "Trains", "Boats"])
            #expect(app.lists.named("Cars").map { Set($0.videoNames) } == [["v1", "w1"]])
            // What is playing stays with the device
            #expect(app.preferences.getSelectedPreset()?.name == "Cars")
            #expect(app.presets.currentPreset?.videoNames.count == 2)
        }
        #expect(phone.sync.others.map(\.kind) == ["iPad"])
    }

    @Test
    func usingICloud_makesThePhoneLikeICloud_andKeepsACopy() async throws {
        let pad = try pad(), phone = try phone()
        try await pad.startAlone()
        let before = phone.disk

        try await phone.join(.useCloud)

        #expect(phone.lists.sameContent(as: pad.lists))
        #expect(phone.copies.contains { $0.presets == before.presets && $0.favorites == before.favorites })
        exchange(pad, phone)
        #expect(phone.lists.sameContent(as: pad.lists))
        #expect(pad.lists.favoriteNames == ["both", "g1"])
    }

    @Test
    func usingThisDevice_makesTheOthersLikeIt_andKeepsWhatICloudHad() async throws {
        let pad = try pad(), phone = try phone()
        try await pad.startAlone()
        let before = pad.disk

        try await phone.join(.useDevice)
        #expect(phone.lists.favoriteNames == ["both", "f1", "f2"])
        #expect(phone.sync.notice == "iCloud gets the 2 presets and 3 favorites of this iPhone in place of what it had. "
            + "Your other devices follow. One that would lose a lot asks first.")
        #expect(phone.copies.contains { $0.reason.contains("from iCloud") && $0.counts == SyncCounts(presets: 2, favorites: 2) })
        exchange(pad, phone)

        #expect(pad.lists.sameContent(as: phone.lists))
        #expect(pad.lists.named("Boats").isEmpty)
        #expect(pad.copies.contains { $0.kind == .routine && $0.presets == before.presets && $0.favorites == before.favorites })
        // The screen of sync may be open at this moment, and this copy is what its user looks for
        #expect(pad.sync.copies.contains { $0.reason == SyncTexts.Reason.removal })
    }

    /// A new phone. Settings has already made its ALF preset there.
    @Test
    func aDeviceWithNothing_takesWhatIsThere_withoutAQuestion() async throws {
        let pad = try pad(), phone = try phone(.nothing)
        try await pad.startAlone()
        phone.preferences.migrateToPresets()
        #expect(phone.lists.presets.map(\.id) == [SyncSeed.alfID])

        phone.cloud.receive()
        await phone.turnOn()

        #expect(phone.sync.status == .on)
        #expect(phone.lists.sameContent(as: pad.lists))
    }

    @Test
    func anALFFromAnotherDevice_isNotAddedAgain() async throws {
        let pad = try pad(.of([.alf(SyncSeed.alfID, selected: true), .sync("q", "Boats", videos: ["w"])])), phone = try phone(.nothing)
        try await pad.startAlone()
        try await phone.join()

        phone.preferences.migrateToPresets()
        #expect(phone.lists.named("ALF").count == 1)
        phone.preferences.deletePreset(withId: SyncSeed.alfID)
        phone.launch()
        phone.preferences.migrateToPresets()
        exchange(phone, pad)

        #expect(phone.lists.named("ALF").isEmpty)
        #expect(pad.lists.named("ALF").isEmpty)
    }

    /// Settings of a new device adds the ALF preset once. Here it was already deleted elsewhere.
    @Test
    func anALFThatWasDeletedElsewhere_isNotAdded() async throws {
        let pad = try pad(.of([.alf(SyncSeed.alfID, selected: true), .sync("q", "Boats", videos: ["w"])])), phone = try phone(.nothing)
        try await pad.startAlone()
        pad.preferences.deletePreset(withId: SyncSeed.alfID)
        pad.sync.sceneIsLeaving()
        try await phone.join()

        phone.preferences.migrateToPresets()

        #expect(phone.lists.presets.map(\.name) == ["Boats"])
    }

    /// The numbers on screen are what the user agrees to.
    @Test
    func anAnswerToOldNumbers_changesNothing() async throws {
        let pad = try pad(), phone = try phone()
        try await pad.startAlone()
        phone.cloud.receive()
        await phone.turnOn()
        let shown = try #require(phone.preview)

        pad.heart("late")
        pad.sync.sceneIsLeaving()
        phone.cloud.receive()
        phone.sync.choose(.useDevice, basis: shown.basis)

        #expect(phone.sync.status == .off)
        #expect(phone.sync.hasNewNumbers)
        #expect(phone.cloud.writes.isEmpty)
        let new = try #require(phone.preview)
        #expect(new.cloud.favorites == shown.cloud.favorites + 1)
        phone.sync.choose(.useDevice, basis: new.basis)
        #expect(phone.sync.status == .on)
    }

    @Test
    func startingAlone_whenSomethingHasComeInTheMeantime_asks() async throws {
        let phone = try phone()
        await phone.turnOn()
        #expect(phone.asks == .nothingFound)
        try await pad().startAlone()
        phone.cloud.receive(notice: false)

        phone.sync.startWithThisDevice()

        #expect(phone.asks == .question)
        #expect(phone.sync.status == .off)
        #expect(phone.cloud.writes.isEmpty)
    }

    /// The screen says to wait, so it has to go on by itself.
    @Test
    func whatArrivesWhileTheUserWaits_isAskedAbout() async throws {
        let phone = try phone()
        await phone.turnOn()
        #expect(phone.asks == .nothingFound)
        try await pad().startAlone()

        phone.cloud.receive(Array(account.values.keys.sorted().prefix(3)))
        await eventually("A part is shown") { phone.asks == .incomplete }
        phone.cloud.receive()
        await eventually("The question is asked") { phone.asks == .question }

        #expect(phone.sync.status == .off)
        #expect(phone.cloud.writes.isEmpty)
    }

    /// Whether anything gets to iCloud is not known: without an account, nothing does.
    @Test
    func startingAlone_doesNotSayThatAnythingIsInICloud() async throws {
        let phone = try phone()
        try await phone.startAlone()
        #expect(phone.sync.notice == "Sync is on. 2 presets and 3 favorites from this iPhone will be sent to iCloud.")
    }

    /// The first download is slow, and arrives in pieces.
    @Test
    func lookingWaitsForAllParts() async throws {
        try await pad().startAlone()
        var timing = SyncedApp.quick
        timing.look = 20
        let phone = try phone(timing: timing)
        phone.sync.turnOn()

        for key in account.values.keys.sorted() {
            #expect(phone.asks == .looking)
            phone.cloud.receive([key])
            try await Task.sleep(for: .milliseconds(5))
        }
        await eventually("The question is asked") { phone.asks == .question }
    }

    @Test
    func withoutRoom_turningOnChangesNothing() async throws {
        let pad = try pad(), phone = try phone()
        try await pad.startAlone()
        account.store(Data(count: CloudReading.byteLimit), forKey: "another part of the app")
        phone.cloud.receive()
        let before = phone.disk
        await phone.turnOn()

        phone.sync.choose(.useCloud, basis: try #require(phone.preview).basis)

        #expect(phone.asks == .failed(.noRoom))
        #expect(phone.sync.status == .off)
        #expect(phone.disk.presets == before.presets)
        #expect(phone.disk.files.isEmpty)
        #expect(phone.cloud.writes.isEmpty)
    }

    /// When iCloud was filled by turning sync on again and again, turning it on once more makes room.
    @Test
    func oldSetsOfThisDevice_canNotKeepSyncFromBeingTurnedOn() async throws {
        let phone = try phone()
        try await phone.startAlone()
        for _ in 0..<3 {
            phone.sync.turnOff()
            await phone.turnOn()
        }
        phone.sync.turnOff()
        let sets = CloudReading(values: account.values, prefix: syncTestPrefix).sets.keys.count
        #expect(sets == 4)
        account.store(Data(count: CloudReading.byteLimit - account.values.reduce(0) { $0 + $1.key.utf8.count + $1.value.count } - 100), forKey: "x")
        phone.cloud.receive()

        await phone.turnOn()

        #expect(phone.sync.status == .on)
        #expect(Set(CloudReading(values: account.values, prefix: syncTestPrefix).sets.keys) == [try #require(phone.memory?.device)])
        #expect(phone.lists.sameContent(as: phoneLists))
    }

    @Test
    func aBuildWithoutTheEntitlement_saysSo() async throws {
        let phone = try phone()
        phone.cloud.isAvailable = false
        phone.sync.turnOn()
        #expect(phone.asks == .failed(.unavailable))
        phone.sync.cancelOffer()
        #expect(phone.sync.status == .off)
        #expect(phone.asks == .nothing)
    }

    // MARK: - While on

    @Test
    func changesGoBothWays() async throws {
        let (phone, pad) = try await pair()

        phone.heart("new")
        phone.unheart("g1")
        phone.presets.addIdentifier(.sync("added"), toPresetWithId: try #require(phone.lists.named("Trains").first).id)
        pad.preferences.renamePreset(withId: try #require(pad.lists.named("Boats").first).id, to: "Ships")
        pad.preferences.setCollections(on: [], off: ["c1"], inPreset: try #require(pad.lists.named("Cars").first).id)
        exchange(phone, pad)

        for app in [phone, pad] {
            #expect(app.lists.favoriteNames == ["both", "f1", "f2", "new"])
            #expect(app.lists.named("Trains").first?.videoNames == ["v2", "added"])
            #expect(Set(app.lists.presets.map(\.name)) == ["Cars", "Trains", "Ships"])
            #expect(app.lists.named("Cars").first?.enabledCollections == [])
        }
        // The text of a favorite is not sent, and the one on the phone is not lost
        #expect(phone.favorites.storedFavorites.first { $0.identifier == "new" }?.description == "Description")
        #expect(pad.favorites.storedFavorites.first { $0.identifier == "new" }?.description == "")
    }

    @Test
    func deletionsStayDeleted_andStaleScreensDeleteNothing() async throws {
        let (phone, pad) = try await pair()

        phone.preferences.deletePreset(withId: try #require(phone.lists.named("Trains").first).id)
        // The lists are emptied by something that is not the user
        pad.favorites.replaceStoredData(Data("[]".utf8))
        _ = pad.preferences.replacePresets([])
        exchange(phone, pad)
        phone.launch()
        pad.launch()
        exchange(pad, phone)

        for app in [phone, pad] {
            #expect(Set(app.lists.presets.map(\.name)) == ["Cars", "Boats"])
            #expect(app.lists.favoriteNames == ["both", "f1", "f2", "g1"])
        }
    }

    @Test
    func whenNothingHasChanged_nothingIsSavedOrPublished() async throws {
        let (phone, _) = try await pair()
        let saves = phone.defaults.saves.count, writes = phone.cloud.writes.count
        let file = try FileManager.default.attributesOfItem(atPath: phone.folder.appendingPathComponent("memory.json").path)[.systemFileNumber] as? Int
        var published = 0
        let watch = [phone.favorites.$favorites.dropFirst().sink { _ in published += 1 },
                     phone.presets.$currentPreset.dropFirst().sink { _ in published += 1 },
                     phone.presets.presetEvents.sink { _ in published += 1 }]

        phone.receiveAndCycle()
        phone.sync.sceneIsLeaving()

        #expect(phone.defaults.saves.count == saves)
        #expect(phone.cloud.writes.count == writes)
        #expect(published == 0)
        #expect(try FileManager.default.attributesOfItem(atPath: phone.folder.appendingPathComponent("memory.json").path)[.systemFileNumber] as? Int == file)
        withExtendedLifetime(watch) {}
    }

    @Test
    func manyChanges_arePublishedOnce() async throws {
        let (phone, pad) = try await pair()
        for number in 0..<20 { pad.heart("n\(number)") }
        pad.sync.sceneIsLeaving()
        var published = 0
        let watch = phone.favorites.$favorites.dropFirst().sink { _ in published += 1 }

        phone.receiveAndCycle()

        #expect(published == 1)
        #expect(phone.lists.favorites.count == 24)
        withExtendedLifetime(watch) {}
    }

    /// Hearts are given quickly, and iCloud doesn't like to be written to all the time.
    @Test
    func theLastChanges_leaveWithTheUser() async throws {
        var timing = SyncedApp.quick
        timing.writeGap = 1000
        timing.quiet = 1000
        let phone = try phone(timing: timing)
        try await phone.startAlone()

        phone.heart("a")
        phone.sync.cycle(.timer)
        phone.heart("b")
        #expect(!sent().hasFavorite("a"))
        phone.sync.sceneIsLeaving()

        #expect(sent().hasFavorite("a") && sent().hasFavorite("b"))
    }

    @Test
    func aWriteThatHadToWait_isMadeUpFor() async throws {
        var timing = SyncedApp.quick
        timing.writeGap = 0.4
        timing.quiet = 1000
        let phone = try phone(timing: timing)
        try await phone.startAlone()

        phone.heart("a")
        phone.sync.cycle(.timer)
        #expect(!sent().hasFavorite("a"))
        await eventually("The change is sent without another one") { sent().hasFavorite("a") }
    }

    @Test
    func changesOfTheUser_andNoticesFromICloud_startACycle() async throws {
        let (phone, pad) = try await pair()

        phone.preferences.addPreset(.sync("new", "New", videos: ["x"]))
        await eventually("It is sent") { sent().hasPreset("new") }
        pad.cloud.receive()
        await eventually("It is added") { pad.lists.preset("new") != nil }
        pad.preferences.deletePreset(withId: "new")
        await eventually("The deletion is sent") { !sent().hasPreset("new") }
        phone.cloud.receive()
        await eventually("It is gone") { phone.lists.preset("new") == nil }
    }

    // MARK: - Kills

    /// Keeps what a kill before or after every save would leave behind.
    private func disks(of app: SyncedApp, during body: () async throws -> Void) async rethrows -> [SyncedApp.Disk] {
        var disks: [SyncedApp.Disk] = []
        app.defaults.onSave = { MainActor.assumeIsolated { disks.append(app.disk) } }
        app.cloud.onWrite = { disks.append(app.disk) }
        defer {
            app.defaults.onSave = nil
            app.cloud.onWrite = nil
        }
        try await body()
        return disks
    }

    @Test
    func aKillAnywhereInACycle_changesNothingInTheEnd() async throws {
        let (phone, pad) = try await pair()
        pad.heart("new")
        pad.unheart("f1")
        pad.preferences.deletePreset(withId: try #require(pad.lists.named("Trains").first).id)
        pad.sync.sceneIsLeaving()
        phone.cloud.receive(notice: false)

        let disks = await disks(of: phone) {
            phone.heart("own")
            phone.sync.cycle(.user)
        }
        #expect(disks.count >= 6)

        // Before the app runs again, the favorite that was just arriving is deleted where it came from
        pad.unheart("new")
        pad.sync.sceneIsLeaving()
        let padPages = pad.cloud.values().filter { $0.key.contains(pad.memory?.device ?? "-") }
        #expect(padPages.count == SyncState.pageCount)

        for (number, disk) in disks.enumerated() {
            let account = FakeAccount()
            let killed = try SyncedApp("iPhone", disk, account: account, vendor: phone.vendor)
            for (key, value) in padPages { account.store(value, forKey: key) }
            killed.receiveAndCycle(.launch)
            // The first save is that of the user's own new favorite
            #expect(killed.lists.favoriteNames == (number == 0 ? ["both", "f2", "g1"] : ["both", "f2", "g1", "own"]), "killed at \(number)")
            #expect(Set(killed.lists.presets.map(\.name)) == ["Cars", "Boats"], "killed at \(number)")
            #expect(killed.memory?.incoming == nil)
        }
    }

    @Test(arguments: SyncChoice.allCases)
    func aKillAnywhereWhileTurningOn_losesNothing(choice: SyncChoice) async throws {
        try await pad().startAlone()
        let phone = try phone()
        phone.cloud.receive()
        await phone.turnOn()
        let basis = try #require(phone.preview).basis
        let before = phone.disk

        let disks = await disks(of: phone) { phone.sync.choose(choice, basis: basis) }
        #expect(phone.sync.status == .on)
        #expect(disks.count > SyncState.pageCount)

        for (number, disk) in disks.enumerated() {
            let killed = try SyncedApp("iPhone", disk, account: account, vendor: phone.vendor)
            // Whatever is gone from the lists is in the copy
            #expect(killed.copies.contains { $0.kind == .first && $0.presets == before.presets && $0.favorites == before.favorites })
            if killed.sync.isOn {
                killed.sync.cycle(.launch)
                #expect(killed.lists.sameContent(as: phone.lists), "killed at \(number)")
            } else if choice == .merge {
                #expect(Set(killed.lists.favoriteNames).isSuperset(of: ["f1", "f2", "both"]), "killed at \(number)")
            }
        }
    }

    // MARK: - Something is wrong

    /// Without a copy nothing may be removed.
    @Test
    func whenNoCopyCanBeKept_nothingIsRemoved() async throws {
        let (phone, pad) = try await pair()
        let copies = phone.folder.appendingPathComponent("copies")
        try FileManager.default.removeItem(at: copies)
        try Data().write(to: copies)
        pad.unheart("f1")
        pad.sync.sceneIsLeaving()
        let before = phone.disk

        phone.receiveAndCycle()

        #expect(phone.sync.status == .paused(.copyMissing))
        #expect(phone.sync.needsAttention)
        #expect(phone.disk.favorites == before.favorites)
        try FileManager.default.removeItem(at: copies)
        phone.sync.syncNow()
        #expect(phone.sync.status == .on)
        #expect(phone.lists.favoriteNames == ["both", "f2", "g1"])
        #expect(phone.copies.first?.favorites == before.favorites)
    }

    @Test
    func aStartThatCanNotBeSaved_leavesSyncOff() async throws {
        let phone = try phone()
        try Data().write(to: phone.folder)
        await phone.turnOn()
        let before = phone.disk

        phone.sync.startWithThisDevice()

        #expect(phone.asks == .failed(.noCopy))
        #expect(!phone.sync.isOn)
        #expect(phone.sync.status == .off)
        #expect(phone.cloud.writes.isEmpty)
        #expect(phone.disk.presets == before.presets)
    }

    /// Copies can be kept here, but what sync knows can't be saved.
    @Test
    func aMemoryThatCanNotBeSaved_stopsAStartAndACycle() async throws {
        let phone = try phone()
        let file = phone.folder.appendingPathComponent("memory.json")
        try FileManager.default.createDirectory(at: file.appendingPathComponent("in the way"), withIntermediateDirectories: true)
        phone.launch()
        phone.sync.turnOn() // reading it fails too, so nothing begins
        #expect(phone.asks == .nothing)
        #expect(phone.sync.status == .paused(.memoryUnreadable))
        try FileManager.default.removeItem(at: file)

        phone.launch()
        await phone.turnOn()
        try FileManager.default.createDirectory(at: file.appendingPathComponent("in the way"), withIntermediateDirectories: true)
        phone.sync.startWithThisDevice()
        #expect(phone.asks == .failed(.notSaved))
        #expect(!phone.sync.isOn)
        #expect(phone.cloud.writes.isEmpty)
        phone.sync.cancelOffer()
        try FileManager.default.removeItem(at: file)

        let pad = try pad()
        try await phone.startAlone()
        try await pad.join()
        exchange(phone, pad)
        pad.unheart("f1")
        pad.sync.sceneIsLeaving()
        let good = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file.appendingPathComponent("in the way"), withIntermediateDirectories: true)
        let before = phone.disk
        phone.receiveAndCycle()
        #expect(phone.sync.status == .paused(.copyMissing))
        #expect(phone.disk.favorites == before.favorites)

        try FileManager.default.removeItem(at: file)
        try good.write(to: file)
        phone.sync.syncNow()
        #expect(phone.sync.status == .on)
        #expect(!phone.lists.favoriteNames.contains("f1"))
    }

    /// The lists were saved, and then what sync knows can't be. The screen says that sync was left as it was.
    @Test(arguments: [SyncChoice.useCloud, .merge])
    func aStartThatFailsHalfWay_putsTheListsBack(choice: SyncChoice) async throws {
        // Arrange
        let pad = try pad(), phone = try phone()
        try await pad.startAlone()
        phone.cloud.receive()
        await phone.turnOn()
        let before = phone.lists
        let file = phone.folder.appendingPathComponent("memory.json")
        phone.defaults.onSave = {
            try? FileManager.default.createDirectory(at: file.appendingPathComponent("in the way"), withIntermediateDirectories: true)
        }

        // Act
        phone.sync.choose(choice, basis: try #require(phone.preview).basis)
        phone.defaults.onSave = nil

        // Assert
        #expect(phone.asks == .failed(.notSaved))
        #expect(!phone.sync.isOn)
        #expect(phone.lists.sameStored(as: before))
        #expect(phone.lists.favorites.map(\.description) == before.favorites.map(\.description))
        #expect(phone.presets.currentPreset?.id == "p1")
        #expect(phone.cloud.writes.isEmpty)
        // The next try asks the same again
        try FileManager.default.removeItem(at: file)
        phone.sync.cancelOffer()
        await phone.turnOn()
        #expect(phone.asks == .question)
    }

    @Test
    func aFullOrDeafStore_isTold_andTheListsStay() async throws {
        let (phone, pad) = try await pair()

        phone.cloud.ignoresWrites = true
        phone.heart("unsent")
        phone.sync.cycle(.user)
        #expect(phone.sync.status == .noRoom)
        #expect(phone.lists.favoriteNames.contains("unsent"))

        phone.cloud.ignoresWrites = false
        phone.sync.syncNow()
        #expect(phone.sync.status == .on)
        exchange(pad)
        #expect(pad.lists.favoriteNames.contains("unsent"))

        // Too large for our own limit: what arrives is still added
        account.store(Data(count: CloudReading.byteLimit), forKey: "another part of the app")
        let writes = phone.cloud.writes.count
        pad.heart("arriving")
        pad.sync.sceneIsLeaving()
        phone.heart("more")
        phone.receiveAndCycle()
        #expect(phone.sync.status == .noRoom)
        #expect(phone.cloud.writes.count == writes)
        #expect(Set(phone.lists.favoriteNames).isSuperset(of: ["arriving", "more"]))
    }

    @Test
    func anotherAccount_pausesSync_andNothingIsWrittenOrLost() async throws {
        let (phone, _) = try await pair()
        let before = phone.disk
        let writes = phone.cloud.writes.count
        let home = phone.account

        phone.cloud.download(from: FakeAccount(), reason: .account)
        #expect(phone.sync.status == .paused(.account))
        #expect(phone.sync.notice == nil, "What it said about iCloud is not known any more")
        #expect(phone.sync.needsAttention)
        phone.sync.cycle(.user)
        phone.launch()
        phone.sync.cycle(.launch)
        phone.sync.sceneIsLeaving()
        #expect(phone.disk.presets == before.presets)
        #expect(phone.disk.favorites == before.favorites)
        #expect(phone.cloud.writes.count == writes)

        // Back in the first account. Deletions made in the meantime count.
        phone.unheart("f1")
        phone.cloud.download(from: home, reason: .account)
        phone.cloud.receive()
        await eventually("It goes on by itself") { phone.sync.status == .on }
        #expect(!phone.lists.favoriteNames.contains("f1"))
        #expect(!sent().hasFavorite("f1"))
    }

    /// The account was changed while the app did not run. The notice comes when the store is opened, and has to be heard before the first cycle.
    @Test
    func anotherAccount_isNoticedBeforeTheFirstCycleOfALaunch() async throws {
        var timing = SyncedApp.quick
        timing.activation = 0.1
        let phone = try phone(timing: timing)
        try await phone.startAlone()
        let other = FakeAccount()
        phone.cloud.onChange = nil
        phone.cloud.download(from: other)
        phone.launch()

        phone.sync.sceneIsActive()
        phone.cloud.onChange?(.account)

        await always("Nothing of this device gets into the other account", for: 0.4) { other.values.isEmpty }
        #expect(phone.sync.status == .paused(.account))
        #expect(phone.lists.sameContent(as: phoneLists))
    }

    @Test
    func checkingAnotherAccount_asks_andCancellingKeepsThePause() async throws {
        let (phone, _) = try await pair()
        let other = FakeAccount()
        try await SyncedApp("iPad", .of([.sync("o", "Other")], favorites: ["o"]), account: other).startAlone()
        phone.cloud.download(from: other, reason: .account)
        let before = phone.disk

        phone.sync.checkAccount()
        await phone.settle()
        #expect(phone.asks == .question)
        phone.sync.cancelOffer()
        #expect(phone.sync.status == .paused(.account))
        #expect(phone.disk.presets == before.presets)

        phone.sync.checkAccount()
        await phone.settle()
        let old = phone.memory?.device
        phone.sync.choose(.merge, basis: try #require(phone.preview).basis)
        #expect(phone.sync.status == .on)
        #expect(phone.memory?.device != old)
        #expect(Set(phone.lists.favoriteNames).isSuperset(of: ["o", "f1", "g1"]))
    }

    /// Signed out, data deleted in the system's settings, or a store that is not filled yet.
    @Test
    func anEmptyStore_isWaitedFor() async throws {
        let (phone, _) = try await pair()
        phone.launch()
        phone.sync.cycle(.launch) // sees its own pages again
        phone.cloud.forget()
        let before = phone.disk
        phone.sync.notice = "Already the same as in iCloud."

        phone.sync.cycle(.user)
        #expect(phone.sync.status == .paused(.waiting))
        #expect(phone.sync.notice == nil, "It is not known any more")
        #expect(!phone.sync.needsAttention)
        phone.now += 25 * 60 * 60
        #expect(phone.sync.needsAttention)
        #expect(phone.disk.favorites == before.favorites)
        #expect(phone.cloud.values().isEmpty)

        phone.cloud.receive()
        await eventually("It goes on by itself") { phone.sync.status == .on }
        #expect(phone.lists.favoriteNames == ["both", "f1", "f2", "g1"])
    }

    /// The first download replaces what the app has just written.
    @Test
    func ownPagesThatAreReplaced_areWrittenAgain() async throws {
        let phone = try phone()
        phone.cloud.isOnline = false
        try await phone.startAlone()
        phone.cloud.isOnline = true

        phone.cloud.download()

        await eventually("They are written again") { account.values.count == SyncState.pageCount }
        #expect(phone.sync.status == .on)
    }

    @Test
    func aBackupOnANewDevice_goesOnUnderANewId() async throws {
        let (phone, pad) = try await pair()
        let backup = phone.disk
        pad.heart("later")
        pad.unheart("f2")
        pad.sync.sceneIsLeaving()

        let restored = try SyncedApp("iPhone", backup, account: account, vendor: "another vendor")
        restored.cloud.forget()
        restored.sync.cycle(.launch)
        #expect(restored.sync.status == .on)
        #expect(restored.memory?.device != phone.memory?.device)
        exchange(restored, pad)

        #expect(restored.lists.sameContent(as: pad.lists))
        #expect(restored.lists.favoriteNames == ["both", "f1", "g1", "later"])
    }

    @Test
    func beforeTheFirstUnlock_nothingIsDone() async throws {
        let (phone, _) = try await pair()
        let writes = phone.cloud.writes.count
        phone.heart("a")
        phone.isUnlocked = false
        phone.sync.cycle(.launch)
        phone.launch()
        phone.sync.sceneIsActive()
        phone.sync.cycle(.launch)
        #expect(phone.cloud.writes.count == writes)

        phone.isUnlocked = true
        phone.vendor = nil
        phone.sync.sceneIsActive()
        phone.sync.cycle(.launch)
        #expect(phone.cloud.writes.count == writes)
    }

    @Test
    func aMemoryThatCanNotBeRead_stopsSync_untilTheUserTurnsItOff() async throws {
        let (phone, pad) = try await pair()
        try Data("damaged".utf8).write(to: phone.folder.appendingPathComponent("memory.json"))
        let writes = phone.cloud.writes.count

        phone.launch()
        phone.sync.sceneIsActive()
        phone.heart("a")
        phone.sync.cycle(.user)
        #expect(phone.sync.status == .paused(.memoryUnreadable))
        #expect(phone.cloud.writes.count == writes)

        phone.sync.turnOff()
        #expect(phone.sync.status == .off)
        try await phone.join()
        exchange(phone, pad)
        #expect(pad.lists.favoriteNames == ["a", "both", "f1", "f2", "g1"])
    }

    // MARK: - Large removals

    @Test(arguments: [true, false])
    func aLargeRemoval_waitsForTheUser(removes: Bool) async throws {
        let names = (0..<20).map { "n\($0)" }
        let pad = try pad(.of(favorites: names)), phone = try phone(.of(favorites: names))
        try await pad.startAlone()
        try await phone.join()
        exchange(pad, phone)
        for name in names.prefix(15) { pad.unheart(name) }
        pad.sync.sceneIsLeaving()

        phone.receiveAndCycle()
        #expect(phone.sync.status == .held)
        #expect(phone.sync.hold?.from == ["iPad"])
        #expect(phone.sync.notice == nil, "It would talk about something else")
        #expect(phone.lists.favorites.count == 20)
        phone.launch()
        phone.sync.cycle(.launch)
        #expect(phone.sync.status == .held)

        phone.sync.answerHold(remove: removes)
        exchange(phone, pad)

        #expect(phone.sync.status == .on)
        #expect(phone.lists.favorites.count == (removes ? 5 : 20))
        #expect(pad.lists.favorites.count == (removes ? 5 : 20))
        if removes { #expect(phone.copies.contains { $0.kind == .choice && $0.counts.favorites == 20 }) }
        #expect(phone.sync.notice == (removes ? "Removed here: 15 favorites."
                                              : "Kept 15 favorites. All of it is put back on your other devices too."))
    }

    @Test
    func anAnswerToALargeRemoval_onlyCountsForWhatWasShown() async throws {
        let names = (0..<20).map { "n\($0)" }
        let pad = try pad(.of(favorites: names)), phone = try phone(.of(favorites: names))
        try await pad.startAlone()
        try await phone.join()
        exchange(pad, phone)
        for name in names.prefix(12) { pad.unheart(name) }
        pad.sync.sceneIsLeaving()
        phone.receiveAndCycle()
        for name in names.suffix(8) { pad.unheart(name) }
        pad.sync.sceneIsLeaving()
        phone.cloud.receive(notice: false)

        phone.sync.answerHold(remove: true)

        #expect(phone.sync.status == .held)
        #expect(phone.lists.favorites.count == 20)
        #expect(phone.sync.hold?.removes.favoritesRemoved == 20)
    }

    // MARK: - Another library

    @Test
    func bothStartedAlone_oneAnswerJoinsThem() async throws {
        let phone = try phone(), pad = try pad()
        try await phone.startAlone()
        try await pad.startAlone()

        phone.receiveAndCycle()
        #expect(phone.sync.status == .choose)
        #expect(phone.sync.needsAttention)
        #expect(phone.lists.favoriteNames == ["both", "f1", "f2"])
        // Sync goes on in the own library
        phone.heart("own")
        phone.sync.cycle(.user)
        #expect(sent().hasFavorite("own"))

        phone.sync.choose(.merge, basis: try #require(phone.preview).basis)
        #expect(phone.sync.status == .on)
        exchange(pad, phone)

        #expect(pad.sync.status == .on)
        #expect(phone.lists.sameContent(as: pad.lists))
        #expect(pad.lists.favoriteNames == ["both", "f1", "f2", "g1", "own"])
        #expect(pad.lists.named("Cars").count == 1)
        // Nothing was removed there: two presets named "Cars" became one
        // Both have the time of the test's clock, so their order says nothing
        #expect(Set(pad.sync.copies.map(\.reason)) == ["before joining presets with the same name", "before turning on"])
    }

    /// Before the answer the other device was in another library, so it was not listed.
    @Test(arguments: [SyncChoice.merge, .useDevice])
    func afterAnAnswerAboutAnotherLibrary_itsDevicesAreListed(choice: SyncChoice) async throws {
        let phone = try phone(), pad = try pad()
        try await phone.startAlone()
        try await pad.startAlone()
        phone.receiveAndCycle()
        #expect(phone.sync.others.isEmpty)

        phone.sync.choose(choice, basis: try #require(phone.preview).basis)

        #expect(phone.sync.status == .on)
        #expect(phone.sync.others.map(\.kind) == ["iPad"])
    }

    /// Both devices still ask, and the user answers on both.
    @Test
    func usingICloudOnBothDevices_emptiesNeither() async throws {
        let phone = try phone(), pad = try pad()
        try await phone.startAlone()
        try await pad.startAlone()
        phone.receiveAndCycle()
        pad.receiveAndCycle()

        phone.sync.choose(.useCloud, basis: try #require(phone.preview).basis)
        pad.sync.choose(.useCloud, basis: try #require(pad.preview).basis)
        exchange(phone, pad)

        #expect(phone.lists.sameContent(as: pad.lists))
        #expect(phone.lists.favoriteNames == ["both", "f1", "f2", "g1"])
        #expect(Set(phone.lists.presets.map(\.name)) == ["Cars", "Trains", "Boats"])
    }

    /// The screen says that nothing was changed. So nothing may be changed later either.
    @Test(arguments: SyncChoice.allCases)
    func anAnswerThatFailed_isForgotten(choice: SyncChoice) async throws {
        // Arrange
        let phone = try phone(), pad = try pad()
        try await phone.startAlone()
        try await pad.startAlone()
        phone.receiveAndCycle()
        let before = phone.disk, memory = phone.memory
        let copies = phone.folder.appendingPathComponent("copies"), aside = phone.folder.appendingPathComponent("aside")
        try FileManager.default.moveItem(at: copies, to: aside)
        try Data().write(to: copies)

        // Act
        phone.sync.choose(choice, basis: try #require(phone.preview).basis)
        #expect(phone.asks == .failed(.noCopy))
        #expect(phone.memory == memory)
        try FileManager.default.removeItem(at: copies)
        try FileManager.default.moveItem(at: aside, to: copies)
        phone.sync.cancelOffer()
        phone.sync.cycle(.timer)

        // Assert
        #expect(phone.asks == .question)
        #expect(phone.disk.presets == before.presets)
        #expect(phone.disk.favorites == before.favorites)
    }

    /// The lists were saved, and then what sync knows can't be.
    @Test
    func anAnswerThatFailsHalfWay_isTakenBack() async throws {
        // Arrange
        let phone = try phone(), pad = try pad()
        try await phone.startAlone()
        try await pad.startAlone()
        phone.receiveAndCycle()
        let before = phone.lists
        let file = phone.folder.appendingPathComponent("memory.json")
        let good = try Data(contentsOf: file)
        phone.defaults.onSave = {
            guard (try? Data(contentsOf: file)) != nil else { return }
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.createDirectory(at: file.appendingPathComponent("in the way"), withIntermediateDirectories: true)
        }

        // Act
        phone.sync.choose(.useCloud, basis: try #require(phone.preview).basis)
        phone.defaults.onSave = nil

        // Assert
        #expect(phone.asks == .failed(.notSaved))
        #expect(phone.lists.sameStored(as: before))
        try FileManager.default.removeItem(at: file)
        try good.write(to: file)
        phone.sync.cancelOffer()
        #expect(phone.asks == .question)
        #expect(phone.lists.sameStored(as: before))
        #expect(phone.memory?.incoming == nil)
    }

    @Test
    func anOldAnswerAboutAnotherLibrary_changesNothing() async throws {
        let phone = try phone(), pad = try pad()
        try await phone.startAlone()
        try await pad.startAlone()
        phone.receiveAndCycle()
        let shown = try #require(phone.preview)
        pad.heart("late")
        pad.sync.sceneIsLeaving()
        phone.cloud.receive(notice: false)

        phone.sync.choose(.useDevice, basis: shown.basis)

        #expect(phone.sync.status == .choose)
        #expect(phone.sync.hasNewNumbers)
        #expect(phone.preview?.cloud.favorites == shown.cloud.favorites + 1)
        phone.sync.cancelOffer()
        #expect(phone.asks == .question)
    }

    /// The question waits for the missing parts, but not for ever.
    @Test
    func anotherLibraryThatIsIncomplete_isAskedAboutLater() async throws {
        let phone = try phone(), pad = try pad()
        try await phone.startAlone()
        try await pad.startAlone()
        let foreign = account.values.keys.filter { $0.contains(pad.memory?.device ?? "-") }.sorted()
        phone.cloud.receive(Array(foreign.prefix(4)), notice: false)

        phone.sync.cycle(.user)
        #expect(phone.sync.status == .on)
        await eventually("It is asked with what is there") { phone.asks == .incomplete }
        #expect(phone.sync.status == .choose)
    }

    // MARK: - Off and back

    @Test
    func turningOff_keepsEverything_andOnAgainAsks() async throws {
        let (phone, pad) = try await pair()
        let device = try #require(phone.memory?.device)
        let values = account.values
        phone.sync.turnOff()
        #expect(account.values == values)
        #expect(phone.lists.favoriteNames == ["both", "f1", "f2", "g1"])
        #expect(phone.sync.notice == "iCloud Sync is off. Everything is still on this iPhone, and your other devices keep what they have.")
        let clouds = phone.cloudsMade
        phone.unheart("f1")
        phone.sync.sceneIsLeaving()
        phone.launch()
        phone.sync.sceneIsActive()
        #expect(phone.cloudsMade == clouds)
        #expect(account.values == values)

        phone.cloud.receive()
        await phone.turnOn()
        #expect(phone.asks == .question)
        phone.sync.choose(.useDevice, basis: try #require(phone.preview).basis)
        #expect(phone.memory?.device != device)
        exchange(pad, phone)
        #expect(pad.lists.favoriteNames == ["both", "f2", "g1"])
    }

    /// Merging takes the name that was changed, on whichever side that was.
    @Test(arguments: [true, false])
    func aRenameWhileSyncWasOff_staysAfterMerging(isElsewhere: Bool) async throws {
        // Arrange
        let (phone, pad) = try await pair()
        phone.sync.turnOff()
        phone.launch()
        (isElsewhere ? pad : phone).preferences.renamePreset(withId: "p2", to: "Old Railways")
        pad.heart("new")
        pad.sync.cycle(.user)

        // Act
        phone.cloud.receive()
        await phone.turnOn()
        phone.sync.choose(.merge, basis: try #require(phone.preview).basis)
        exchange(phone, pad)

        // Assert
        #expect(phone.sync.status == .on)
        for app in [phone, pad] {
            #expect(app.lists.presets.first { $0.id == "p2" }?.name == "Old Railways")
            #expect(app.lists.named("Trains").isEmpty)
        }
    }

    @Test
    func whenTheCopyInICloudWasDeleted_syncTurnsOff_andStaysOnNextTime() async throws {
        let (phone, _) = try await pair()
        let before = phone.disk
        for key in account.values.keys { account.store(nil, forKey: key) }
        account.store(Data("reset-1".utf8), forKey: SyncKey.reset(prefix: syncTestPrefix))

        phone.cloud.forget()
        phone.receiveAndCycle()
        #expect(phone.sync.status == .off)
        #expect(phone.sync.notice != nil)
        #expect(phone.disk.presets == before.presets)
        #expect(phone.disk.favorites == before.favorites)

        try await phone.startAlone()
        phone.launch()
        phone.sync.cycle(.launch)
        #expect(phone.sync.status == .on)
    }

    @Test
    func puttingACopyBack_givesTheExactBytes_andChangesNoOtherDevice() async throws {
        let damaged = Data(#"[{"broken":1},{"identifier":"f","collection":"c","title":"t","description":"d","videoURLString":"https://archive.org/f.mp4","startPosition":1}]"#.utf8)
        let pad = try pad(), phone = try phone()
        try await pad.startAlone()
        phone.favorites.replaceStoredData(damaged)
        let before = phone.disk
        try await phone.join(.useCloud)
        exchange(pad, phone)
        #expect(phone.lists.favoriteNames == ["both", "g1"])
        let now = phone.disk

        let copy = try #require(phone.copies.first { $0.kind == .first })
        try phone.sync.putBack(copy)

        #expect(phone.sync.status == .off)
        #expect(phone.disk.presets == before.presets)
        #expect(phone.disk.favorites == damaged)
        #expect(phone.lists.favoriteNames == ["f"])
        #expect(phone.presets.currentPreset?.id == "p1")
        #expect(phone.copies.contains { $0.presets == now.presets && $0.favorites == now.favorites })
        exchange(pad)
        #expect(pad.lists.favoriteNames == ["both", "g1"])
    }

    /// Which preset is playing is the choice of the device, also in a copy of what iCloud had.
    @Test
    func aCopyOfICloud_keepsThePlayingPreset() async throws {
        let pad = try pad(.of([.alf(SyncSeed.alfID, selected: true), .sync("p2", "Trains", videos: ["w"])], dated: ["g1"]))
        let phone = try phone(.of([.sync("p2", "Trains", videos: ["v"], selected: true)], dated: ["f1"]))
        try await pad.startAlone()
        try await phone.join(.useDevice)

        try phone.sync.putBack(try #require(phone.copies.first { $0.reason.contains("from iCloud") }))

        #expect(phone.lists.named("ALF").count == 1)
        #expect(phone.preferences.getSelectedPreset()?.id == "p2")
    }

    /// Without the default feed the app needs a preset, and makes one at each launch without any. All devices have to make the same one.
    @Test
    func afterTheLastPresetIsDeleted_thereIsOnlyOneNewOne() async throws {
        let lists = SyncLists.of([.sync("p", "Cars", videos: ["v"], selected: true)], dated: ["f"])
        let phone = try phone(lists), pad = try pad(lists)
        for app in [phone, pad] { app.preferences.setUseDefaultCollections(false) }
        try await phone.startAlone()
        try await pad.join()
        exchange(phone, pad)

        phone.preferences.deletePreset(withId: "p")
        exchange(phone, pad)
        for _ in 0..<2 {
            phone.launch()
            pad.launch()
            exchange(phone, pad)
        }

        for app in [phone, pad] { #expect(app.lists.presets.map(\.name) == ["Current"]) }

        // It is deleted as well, made again, and used
        phone.preferences.deletePreset(withId: SyncSeed.currentID)
        exchange(phone, pad)
        phone.launch()
        pad.launch()
        exchange(phone, pad)
        #expect(phone.preferences.addVideo(UserSelectedIdentifier(id: "w", identifier: "w", title: "w", collection: "test", fileCount: 1), toPreset: SyncSeed.currentID))
        exchange(phone, pad)
        for app in [phone, pad] {
            #expect(app.lists.presets.map(\.name) == ["Current"])
            #expect(app.lists.presets.first?.videoNames == ["w"])
        }
    }

    private func sent() -> SyncState {
        CloudReading(values: account.values, prefix: syncTestPrefix).sets.values.state
    }
}

private extension SyncLists {
    /// Favorites of different days, newest first, as they are in the app
    static func of(_ presets: [FeedPreset], dated favorites: [String]) -> SyncLists {
        SyncLists(presets: presets, favorites: favorites.enumerated().map { .sync($0.element, date: 1000 - Double($0.offset)) })
    }
}
