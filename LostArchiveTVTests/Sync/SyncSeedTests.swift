import Foundation
import Testing
@testable import LATV

/// The presets that the app makes by itself, "ALF" and "Current". They have the same id on every device, so a new one
/// must never count as an edit of what somebody has made of it on another device.
@MainActor
struct SyncSeedTests {
    private let account = FakeAccount()

    private func app(_ kind: String, _ lists: SyncLists) throws -> SyncedApp {
        try SyncedApp(kind, lists, account: account)
    }

    /// The iPhone has made something else of its ALF preset, and syncs.
    private func phoneWithCartoons() async throws -> SyncedApp {
        let phone = try app("iPhone", .of([.alf("old-alf", selected: true), .sync("p1", "Cars", videos: ["v1"])]))
        try await phone.startAlone()
        phone.preferences.renamePreset(withId: SyncSeed.alfID, to: "Cartoons")
        #expect(phone.preferences.addVideo(.sync("toon"), toPreset: SyncSeed.alfID))
        phone.preferences.removeVideo(SyncSeed.alfVideo, fromPreset: SyncSeed.alfID)
        phone.sync.cycle(.user)
        return phone
    }

    private func expectCartoons(_ apps: SyncedApp..., sourceLocation: SourceLocation = #_sourceLocation) {
        for app in apps {
            #expect(app.lists.preset(SyncSeed.alfID)?.name == "Cartoons", "\(app.kind)", sourceLocation: sourceLocation)
            #expect(app.lists.preset(SyncSeed.alfID)?.videoNames == ["toon"], "\(app.kind)", sourceLocation: sourceLocation)
            #expect(app.lists.presets.count == 2, "\(app.kind)", sourceLocation: sourceLocation)
        }
    }

    /// The main case: a second device that only has the ALF preset of a new install.
    @Test
    func aNewDevice_takesWhatWasMadeOfALF_andIsToldNothingOfARemoval() async throws {
        let phone = try await phoneWithCartoons()
        let pad = try app("iPad", .of([.alf("pad-alf", selected: true)]))

        pad.cloud.receive()
        await pad.turnOn()
        #expect(pad.asks == .nothing)
        #expect(pad.sync.notice == "Added from iCloud: 2 presets.")
        exchange(phone, pad)

        expectCartoons(phone, pad)
    }

    @Test
    func mergingADeviceWithAnUntouchedALF_keepsWhatWasMadeOfIt() async throws {
        let phone = try await phoneWithCartoons()
        let pad = try app("iPad", .of([.alf("pad-alf", selected: true)], favorites: ["g"]))

        pad.cloud.receive()
        await pad.turnOn()
        let preview = try #require(pad.preview)
        let merge = try #require(preview.outcomes[.merge])
        #expect(!merge.here.removesSomething)
        #expect(merge.elsewhere.presetsChanged.isEmpty)
        pad.sync.choose(.merge, basis: preview.basis)
        exchange(phone, pad)

        expectCartoons(phone, pad)
        #expect(phone.lists.favoriteNames == ["g"])
    }

    /// The iPad found nothing in iCloud yet and started alone, so its untouched ALF is newer than the edits of the iPhone.
    @Test(arguments: [false, true])
    func anUntouchedALFThatWasSentLater_givesWayToo(phoneAnswers: Bool) async throws {
        let phone = try await phoneWithCartoons()
        let pad = try app("iPad", .of([.alf("pad-alf", selected: true)]))
        pad.now = syncTestDate.addingTimeInterval(60)
        try await pad.startAlone()

        if phoneAnswers {
            phone.receiveAndCycle()
            phone.sync.choose(.merge, basis: try #require(phone.preview).basis)
        }
        exchange(pad, phone)

        #expect(phone.asks == .nothing && pad.asks == .nothing)
        expectCartoons(phone, pad)
    }

    /// The other way round: iCloud has the untouched one, and this device has made something of its own.
    @Test
    func whatThisDeviceMadeOfALF_staysWhenICloudHasAnUntouchedOne() async throws {
        let pad = try app("iPad", .of([.alf(SyncSeed.alfID, selected: true), .sync("p1", "Cars", videos: ["v1"])]))
        try await pad.startAlone()
        let phone = try app("iPhone", .of([.sync(SyncSeed.alfID, "Cartoons", videos: ["toon"], selected: true)]))

        try await phone.join()
        exchange(phone, pad)

        expectCartoons(phone, pad)
    }

    /// Both devices sync already, and Settings makes the ALF preset on each. One is changed before the other has heard of it.
    @Test
    func anALFMadeOnBothDevicesWhileTheySync_isTheOneThatWasChanged() async throws {
        let phone = try app("iPhone", .of([.sync("p1", "Cars", videos: ["v1"], selected: true)]))
        let pad = try app("iPad", .nothing)
        try await phone.startAlone()
        try await pad.join()
        exchange(phone, pad)

        for app in [phone, pad] { app.preferences.migrateToPresets() }
        phone.preferences.renamePreset(withId: SyncSeed.alfID, to: "Cartoons")
        #expect(phone.preferences.addVideo(.sync("toon"), toPreset: SyncSeed.alfID))
        phone.preferences.removeVideo(SyncSeed.alfVideo, fromPreset: SyncSeed.alfID)
        exchange(phone, pad)

        for app in [phone, pad] { #expect(app.sync.status == .on, "\(app.kind)") }
        expectCartoons(phone, pad)
        #expect(pad.sync.notice == "Added from iCloud: 1 preset.")
        #expect(pad.copies.count == 1, "Nothing of the user went, so there is only the copy from turning on")
    }

    @Test
    func anEmptyCurrent_doesNotRenameWhatWasMadeOfIt() async throws {
        let phone = try app("iPhone", .of([.sync(SyncSeed.currentID, "Trains", videos: ["t1"], selected: true)]))
        try await phone.startAlone()
        let pad = try app("iPad", .of([.sync(SyncSeed.currentID, "Current", selected: true)], favorites: ["g"]))

        try await pad.join()
        exchange(phone, pad)

        for app in [phone, pad] {
            #expect(app.lists.presets.map(\.name) == ["Trains"])
            #expect(app.lists.presets.first?.videoNames == ["t1"])
        }
    }

    /// New installs on both devices, and the user has made different things of the app's preset.
    @Test(arguments: [SyncSeed.alfID, SyncSeed.currentID])
    func twoPresetsOfTheAppWithDifferentNames_stayTwo(id: String) async throws {
        let phone = try app("iPhone", .of([.sync(id, "Trains", videos: ["t1", "t2"], selected: true)]))
        let pad = try app("iPad", .of([.sync(id, "Cars", videos: ["c1"], selected: true)]))
        try await phone.startAlone()

        pad.cloud.receive()
        await pad.turnOn()
        let preview = try #require(pad.preview)
        #expect(preview.outcomes[.merge]?.here.presetsAdded == ["Trains"])
        #expect(preview.outcomes[.merge]?.here.presetsChanged == [])
        pad.sync.choose(.merge, basis: preview.basis)
        exchange(phone, pad)

        for app in [phone, pad] {
            #expect(app.lists.named("Trains").first?.videoNames == ["t1", "t2"])
            #expect(app.lists.named("Cars").first?.videoNames == ["c1"])
            #expect(app.lists.presets.count == 2)
        }
        #expect(pad.lists.named("Cars").first?.isSelected == true)
    }

    /// With the same name they are one preset, as for every other pair of presets.
    @Test
    func twoPresetsOfTheAppWithTheSameName_areOne() async throws {
        let phone = try app("iPhone", .of([.sync(SyncSeed.currentID, "Current", videos: ["t1"], selected: true)]))
        let pad = try app("iPad", .of([.sync(SyncSeed.currentID, "current", videos: ["c1"], selected: true)]))
        try await phone.startAlone()

        try await pad.join()
        exchange(phone, pad)

        for app in [phone, pad] { #expect(app.lists.presets.map(\.videoNames) == [["t1", "c1"]]) }
    }

    /// Without the default feed the app makes an empty "Current" at each launch without a preset, always with the same id.
    @Test
    func aCurrentThatIsMadeAgain_isEmpty_onEveryDevice() async throws {
        let phone = try app("iPhone", .of([.sync("p", "Cars", videos: ["v"], selected: true)]))
        let pad = try app("iPad", .nothing)
        phone.preferences.setUseDefaultCollections(false)
        try await phone.startAlone()
        try await pad.join()
        exchange(phone, pad)

        phone.preferences.deletePreset(withId: "p")
        phone.launch()
        #expect(phone.preferences.addVideo(.sync("old1"), toPreset: SyncSeed.currentID))
        #expect(phone.preferences.addVideo(.sync("old2"), toPreset: SyncSeed.currentID))
        phone.preferences.setCollections(on: ["old-collection"], off: [], inPreset: SyncSeed.currentID)
        exchange(phone, pad)
        #expect(pad.lists.preset(SyncSeed.currentID)?.videoNames == ["old1", "old2"])

        phone.preferences.deletePreset(withId: SyncSeed.currentID)
        exchange(phone, pad)
        phone.launch()
        exchange(phone, pad)

        for app in [phone, pad] {
            #expect(app.lists.presets.map(\.id) == [SyncSeed.currentID])
            #expect(app.lists.presets.first?.videoNames == [])
            #expect(app.lists.presets.first?.enabledCollections == [])
        }
    }

    /// The other device has added a video and has not heard of the deletion. An edit beats a deletion, so the preset is
    /// back as it was, and the new empty one does not take its place.
    @Test
    func aCurrentThatWasEditedElsewhere_comesBackInsteadOfTheNewOne() async throws {
        let phone = try app("iPhone", .of([.sync(SyncSeed.currentID, "Trains", videos: ["t1"], selected: true)]))
        let pad = try app("iPad", .nothing)
        phone.preferences.setUseDefaultCollections(false)
        try await phone.startAlone()
        try await pad.join()
        exchange(phone, pad)

        phone.preferences.deletePreset(withId: SyncSeed.currentID)
        #expect(pad.preferences.addVideo(.sync("t2"), toPreset: SyncSeed.currentID))
        pad.sync.cycle(.user)
        phone.launch()
        #expect(phone.lists.presets.map(\.name) == ["Current"])
        exchange(phone, pad)

        for app in [phone, pad] {
            #expect(app.lists.presets.map(\.name) == ["Trains"])
            #expect(app.lists.presets.first?.videoNames == ["t1", "t2"])
        }
    }

    /// A preset that is put back from a copy, after it got another video and was deleted. Putting back turns sync off.
    @Test
    func aDeletedPresetThatIsPutBack_holdsWhatTheCopyHolds() async throws {
        let phone = try app("iPhone", .of([.sync("p", "Cars", videos: ["v1"], selected: true), .sync("q", "Boats", videos: ["w"])]))
        let pad = try app("iPad", .nothing)
        try await phone.startAlone()
        try await pad.join()
        exchange(phone, pad)
        let copy = try #require(phone.copies.first)

        #expect(phone.preferences.addVideo(.sync("later"), toPreset: "p"))
        exchange(phone, pad)
        phone.preferences.deletePreset(withId: "p")
        exchange(phone, pad)
        #expect(pad.lists.preset("p") == nil)
        try phone.sync.putBack(copy)
        try await phone.join()
        exchange(phone, pad)

        for app in [phone, pad] { #expect(app.lists.preset("p")?.videoNames == ["v1"]) }
    }

    /// An ALF that got more videos and was deleted. A device with an ALF of its own brings back the preset, not the videos.
    @Test
    func anALFThatIsBroughtBack_holdsOnlyWhatTheDeviceHas() async throws {
        let phone = try app("iPhone", .of([.alf(SyncSeed.alfID, selected: true), .sync("p1", "Cars", videos: ["v1"])]))
        try await phone.startAlone()
        #expect(phone.preferences.addVideo(.sync("more"), toPreset: SyncSeed.alfID))
        phone.sync.cycle(.user)
        phone.preferences.deletePreset(withId: SyncSeed.alfID)
        phone.sync.cycle(.user)
        let pad = try app("iPad", .of([.alf("pad-alf", selected: true)], favorites: ["g"]))

        try await pad.join()
        exchange(phone, pad)

        for app in [phone, pad] { #expect(app.lists.preset(SyncSeed.alfID)?.videoNames == [SyncSeed.alfVideo]) }
    }
}
