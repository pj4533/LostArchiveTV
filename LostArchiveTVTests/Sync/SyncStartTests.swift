import Foundation
import Testing
@testable import LATV

struct SyncStartTests {
    private let me = "device00"
    private let other = "otherdev"

    private func apply(_ choice: SyncChoice, _ lists: SyncLists, cloud: SyncState, mine: SyncState = SyncState(), isFirst: Bool = true,
                       seeds: SyncState.Seeds = .keep, alfWasDeleted: Bool = false) -> SyncOutcome {
        SyncStart.apply(choice, lists: lists, cloud: cloud, mine: mine, isFirst: isFirst, seeds: seeds,
                        alfWasDeleted: alfWasDeleted, device: me, now: syncTestDate)
    }

    private func decide(_ lists: SyncLists, _ sets: [DeviceSet], mine: SyncState = SyncState(), isFirst: Bool = true,
                        alfWasDeleted: Bool = false, reading: CloudReading? = nil) throws -> SyncDecision {
        SyncStart.decide(lists: lists, sets: sets, mine: mine, isFirst: isFirst, reading: try reading ?? CloudReading(sets),
                         alfWasDeleted: alfWasDeleted, device: me, now: syncTestDate)
    }

    private func preview(_ decision: SyncDecision) throws -> SyncPreview {
        guard case .ask(let preview) = decision else {
            Issue.record("No question: \(decision)")
            throw CancellationError()
        }
        return preview
    }

    private func randomLists(_ side: String, _ random: inout SyncRandom) -> SyncLists {
        var presets = (0..<Int.random(in: 0...4, using: &random)).map { number in
            let isEmpty = random.chance(20)
            return FeedPreset.sync(random.chance(20) ? "shared\(number)" : "\(side)\(number)", ["Cars", "cars ", "Trains", "New"].randomElement(using: &random) ?? "",
                                   videos: isEmpty ? [] : (0..<4).filter { _ in random.chance(50) }.map { "v\($0)" },
                                   collections: isEmpty ? [] : (0..<4).filter { _ in random.chance(50) }.map { "c\($0)" })
        }
        if random.chance(50) { presets.append(.alf("alf-\(side)")) }
        if !presets.isEmpty { presets[0].isSelected = true }
        return .of(presets, favorites: (0..<6).filter { _ in random.chance(50) }.map { "f\($0)" })
    }

    // MARK: - The three choices

    @Test
    func merge_keepsEverythingFromBothSides() {
        var random = SyncRandom(1)
        for _ in 0..<1000 {
            // Arrange
            let here = randomLists("a", &random)
            let there = SyncState.started(randomLists("b", &random), device: other)

            // Act
            let result = apply(.merge, here, cloud: there)

            // Assert - every favorite, and every preset with its contents under its own or a joined id
            #expect(Set(result.lists.favoriteNames) == Set(here.favoriteNames + there.plainLists.favoriteNames))
            for preset in here.presets + there.plainLists.presets {
                #expect(result.lists.presets.contains { kept in
                    // Of two names for one id, one is lost, but never the preset
                    (kept.id == preset.id || SyncState.comparable(kept.name) == SyncState.comparable(preset.name))
                        && Set(kept.videoNames).isSuperset(of: preset.videoNames)
                        && Set(kept.enabledCollections).isSuperset(of: preset.enabledCollections)
                })
            }
            #expect(!result.here.removesSomething)
            #expect(!result.elsewhere.removesSomething)
            // A second time changes nothing
            let again = apply(.merge, result.lists, cloud: result.state, mine: result.state, isFirst: false)
            #expect(again.lists.sameStored(as: result.lists))
        }
    }

    /// Sync was off here, and the name is the one from before. So the other name is a rename, and this one is none.
    @Test
    func merge_keepsARenameThatWasMadeElsewhereWhileSyncWasOff() {
        let here = SyncLists.of([.sync("p", "Trains", videos: ["v"]), .sync("q", "Fast Cars", videos: ["w"])])
        let there = SyncState.started(.of([.sync("p", "Old Railways", videos: ["v"]), .sync("q", "Cars", videos: ["w"])]), device: other)

        let result = SyncStart.apply(.merge, lists: here, cloud: there, mine: SyncState(), isFirst: true, seeds: .giveWay, alfWasDeleted: false,
                                     knownNames: ["p": "Trains", "q": "Cars"], device: me, now: syncTestDate)

        // "Fast Cars" was typed here while sync was off
        #expect(result.lists.presets.map(\.name) == ["Old Railways", "Fast Cars"])
        // Without any knowledge the device is taken to have the newer name
        #expect(apply(.merge, here, cloud: there).lists.presets.map(\.name) == ["Trains", "Fast Cars"])
    }

    @Test
    func turningOff_remembersTheNames() {
        var memory = SyncMemory(isOn: true, device: me, state: .started(.of([.sync("p", "Trains")]), device: me), libraries: ["l"])
        memory.turnOff()
        #expect(memory.namesWhenOff == ["p": "Trains"])
        // Off already: nothing is known any more that could replace them
        memory.turnOff()
        #expect(memory.namesWhenOff == ["p": "Trains"])
    }

    @Test
    func useCloud_givesExactlyWhatICloudHas() {
        var random = SyncRandom(2)
        for _ in 0..<300 {
            let here = randomLists("a", &random)
            let there = SyncState.started(randomLists("b", &random), device: other)
            // Turning on, and an answer while this device already syncs with others
            for mine in [SyncState(), .started(here, device: me)] {
                let result = apply(.useCloud, here, cloud: there, mine: mine, isFirst: mine == SyncState())
                #expect(result.lists.sameContent(as: there.plainLists))
                #expect(result.elsewhere.isEmpty || result.elsewhere.presetsJoined != [])
            }
        }
    }

    @Test
    func useDevice_leavesTheDeviceAsItIs() {
        var random = SyncRandom(3)
        for _ in 0..<300 {
            var here = randomLists("a", &random)
            here.favorites = here.favorites.map { .sync($0.identifier, date: 5000) }
            let there = SyncState.started(randomLists("b", &random), device: other)
            for mine in [SyncState(), .started(here, device: me)] {
                let result = apply(.useDevice, here, cloud: there, mine: mine, isFirst: mine == SyncState())
                #expect(result.here.isEmpty || result.here.presetsJoined != [])
                #expect(result.here.removals == [])
                #expect(result.lists.presets.count == here.presets.count)
                #expect(result.lists.favoriteContents == here.favoriteContents)
                // The other device follows
                #expect(there.joined(result.state).plainLists.sameContent(as: result.lists))
            }
        }
    }

    /// Without new additions, two devices that both choose this at the same time would empty each other.
    @Test
    func useDevice_onBothAtOnce_losesNothing() {
        let (a, b) = (SyncLists.of([.sync("a", "Cars", videos: ["1"])], favorites: ["fa", "both"]),
                      SyncLists.of([.sync("b", "Boats", videos: ["2"])], favorites: ["fb", "both"]))
        let (publishedA, publishedB) = (SyncState.started(a, device: "aaaaaaaa"), SyncState.started(b, device: "bbbbbbbb"))
        let resultA = SyncStart.apply(.useDevice, lists: a, cloud: publishedB, mine: publishedA, isFirst: false, seeds: .keep, alfWasDeleted: false, device: "aaaaaaaa", now: syncTestDate)
        let resultB = SyncStart.apply(.useDevice, lists: b, cloud: publishedA, mine: publishedB, isFirst: false, seeds: .keep, alfWasDeleted: false, device: "bbbbbbbb", now: syncTestDate)
        let lists = resultA.state.joined(resultB.state).plainLists
        #expect(lists.favoriteNames == ["both", "fa", "fb"])
        #expect(Set(lists.presets.map(\.name)) == ["Cars", "Boats"])
    }

    /// A removal that has not arrived yet must not take what the user has just chosen to keep.
    @Test
    func merge_protectsFromRemovalsThatAreStillOnTheirWay() {
        let lists = SyncLists.of([.sync("p", "Trains", videos: ["v"])], favorites: ["f"])
        let cloud = SyncState.started(lists, device: other)
        var late = cloud
        late.remove(.favorite("f"))
        late.remove(.preset("p"))
        let result = apply(.merge, lists, cloud: cloud).state.joined(late).plainLists
        #expect(result.sameContent(as: lists))
    }

    /// The library of this device already holds its additions, so a deletion by another device of it still counts.
    @Test
    func mergeWhileOn_doesNotUndoADeletionInTheOwnLibrary() {
        let lists = SyncLists.of(favorites: ["f", "k"])
        let mine = SyncState.started(lists, device: me)
        var deleted = mine
        deleted.remove(.favorite("f"))
        let foreign = SyncState.started(.of(favorites: ["p"]), device: other)
        let result = apply(.merge, lists, cloud: foreign, mine: mine, isFirst: false)
        #expect(result.state.joined(deleted).plainLists.favoriteNames == ["k", "p"])
    }

    // MARK: - Pairing

    @Test
    func presetsOfTheSameName_areJoined() throws {
        // Arrange
        let here = SyncLists.of([.sync("a", " trains", videos: ["1"], selected: true), .alf("alf-a"), .sync("n", "New", videos: ["3"])])
        let there = SyncState.started(.of([.sync("b", "Trains", videos: ["2"]), .alf("alf-b"), .sync("e", "New")]), device: other)

        // Act
        let result = apply(.merge, here, cloud: there)

        // Assert - an empty preset plays everything, so the two called New are not the same
        #expect(Set(result.lists.presets.map(\.id)) == ["b", SyncSeed.alfID, "n", "e"])
        #expect(result.lists.preset("b")?.videoNames.sorted() == ["1", "2"])
        #expect(result.lists.presets.filter(\.isSelected).map(\.id) == ["b"])
        #expect(result.here.presetsJoined == [" trains"])
    }

    /// Both were in iCloud before. Whoever answers, every device has to end with the same one.
    @Test(arguments: [("a", "b"), ("b", "a")])
    func twoPublishedPresetsOfOneName_becomeOne(mineID: String, theirID: String) {
        let here = SyncLists.of([.sync(mineID, "Trains", videos: ["1"], collections: ["x"], selected: true)])
        let there = SyncLists.of([.sync(theirID, "Trains", videos: ["2"], collections: ["y"])])
        let (mine, cloud) = (SyncState.started(here, device: me), SyncState.started(there, device: other))

        for choice in [SyncChoice.merge, .useDevice] {
            let result = apply(choice, here, cloud: cloud, mine: mine, isFirst: false)
            let all = cloud.joined(result.state).plainLists
            #expect(all.presets.map(\.id) == ["a"])
            #expect(Set(all.presets.first?.videoNames ?? []) == (choice == .merge ? ["1", "2"] : ["1"]))
            #expect(Set(all.presets.first?.enabledCollections ?? []) == (choice == .merge ? ["x", "y"] : ["x"]))
            #expect(result.lists.presets.first?.isSelected == true)
        }
    }

    @Test
    func aPresetOfTheSameName_doesNotTakeTheIDOfAnother() {
        // "p2" was deleted here in a way that nobody knows of, "p1" has its name and is unknown in iCloud
        let here = SyncLists.of([.sync("p1", "New", videos: ["x"]), .sync("p2", "New", videos: ["y"])])
        let there = SyncState.started(.of([.sync("p2", "New", videos: ["y"])]), device: other)
        let result = apply(.merge, here, cloud: there).lists
        #expect(result.preset("p1")?.videoNames == ["x"])
        #expect(result.preset("p2")?.videoNames == ["y"])
        #expect(result.presets.count == 2)
    }

    @Test
    func anIDThatIsThereTwice_getsANewOne() {
        let here = SyncLists.of([.sync("p", "One", videos: ["x"]), .sync("p", "Two", videos: ["y"])])
        let result = apply(.merge, here, cloud: SyncState()).lists
        #expect(result.named("One").first?.videoNames == ["x"])
        #expect(result.named("Two").first?.videoNames == ["y"])
    }

    // MARK: - Decisions

    @Test
    func nothingFound_isNeverCalledEmpty() throws {
        guard case .nothingFound = try decide(.of(favorites: ["f"]), []) else { return #expect(Bool(false)) }
    }

    @Test
    func aNewerApp_stopsEverything() throws {
        let set = DeviceSet(other, .started(.of(favorites: ["f"]), device: other))
        var values = try set.values()
        values["t1.newerdev.0"] = Data([9])
        guard case .needsNewerApp = try decide(.nothing, [set], reading: CloudReading(values: values, prefix: syncTestPrefix)) else {
            return #expect(Bool(false))
        }
    }

    /// A device that has something is always asked when the two sides differ.
    @Test
    func aDifference_isAlwaysAskedAbout() throws {
        var random = SyncRandom(4)
        var (same, taken, asked) = (0, 0, 0)
        for _ in 0..<500 {
            let here = random.chance(10) ? .of([.alf()]) : randomLists("a", &random)
            let there = SyncState.started(random.chance(20) ? here : randomLists("b", &random), device: other)
            switch try decide(here, [DeviceSet(other, there)]) {
            case .same(let outcome):
                same += 1
                #expect(!outcome.here.removesSomething && outcome.here.favoritesAdded == 0 && outcome.here.presetsAdded == [])
                #expect(outcome.lists.sameContent(as: there.plainLists))
            case .takeCloud(let outcome):
                taken += 1
                #expect(here.isNothing)
                #expect(outcome.lists.sameContent(as: there.plainLists))
            case .ask(let preview):
                asked += 1
                #expect(!here.isNothing)
                #expect(preview.outcomes.count == 3 && !preview.isIncomplete)
            case .nothingFound, .needsNewerApp:
                Issue.record("Not possible")
            }
        }
        #expect(same > 20)
        #expect(taken > 2)
        #expect(asked > 100)
    }

    @Test
    func whileSomethingIsMissing_onlyMergeIsOffered() throws {
        let set = DeviceSet(other, .started(.of([.sync("p", "Cars", videos: ["v"])], favorites: ["f"]), device: other), without: [3])
        for lists in [SyncLists.nothing, .of(favorites: ["f"])] {
            let preview = try preview(decide(lists, [set]))
            #expect(preview.isIncomplete)
            #expect(Array(preview.outcomes.keys) == [.merge])
        }
    }

    @Test
    func aDamagedPage_countsAsMissing() throws {
        let set = DeviceSet(other, .started(.of(favorites: ["f"]), device: other))
        var values = try set.values()
        values["t1.damaged0.0"] = Data([1, 0])
        let reading = CloudReading(values: values, prefix: syncTestPrefix)
        #expect(try preview(decide(.of(favorites: ["f"]), [set], reading: reading)).isIncomplete)
    }

    @Test
    func aDeviceWithNothing_takesICloud_withoutItsOwnSeeds() throws {
        // Arrange - the other device deleted ALF before there was any sync
        let cloud = apply(.merge, .of([.sync("b", "Trains", videos: ["y"])], favorites: ["f"]), cloud: SyncState(), alfWasDeleted: true).state
        let fresh = SyncLists.of([.alf("random", selected: true), .sync("current", "Current")])

        // Act and assert
        guard case .takeCloud(let outcome) = try decide(fresh, [DeviceSet(other, cloud)]) else { return #expect(Bool(false)) }
        #expect(outcome.lists.presets.map(\.name) == ["Trains"])
        #expect(outcome.lists.presets.map(\.isSelected) == [true])
        #expect(outcome.lists.favoriteNames == ["f"])
        // The user has never seen them, and must not read that something was removed
        #expect(!outcome.here.removesSomething)
        #expect(outcome.here.presetsAdded.count == 1 && outcome.here.favoritesAdded == 1)

        // One that has something is asked, and Merge brings ALF back
        var used = fresh
        used.favorites = [.sync("mine")]
        let preview = try preview(decide(used, [DeviceSet(other, cloud)]))
        #expect(preview.outcomes[.merge]?.lists.named("ALF").count == 1)
        #expect(preview.outcomes[.merge]?.bringsBack == SyncCounts(presets: 1, favorites: 0))
    }

    @Test
    func aRecordedDeletionOfALF_removesNobodysALF() {
        let there = SyncState.started(.of([.alf()]), device: other)
        let here = apply(.merge, .of([.sync("p", "Cars", videos: ["v"])]), cloud: SyncState(), alfWasDeleted: true)
        #expect(here.state.isRemoved(.preset(SyncSeed.alfID)))
        #expect(here.state.joined(there).plainLists.named("ALF").count == 1)
    }

    @Test
    func theNumbersShown_areThoseOfWhatHappens() throws {
        // Arrange
        let here = SyncLists.of([.sync("a", "Trains", videos: ["1", "2"], collections: ["x"]), .sync("c", "Cars", videos: ["3"])], favorites: ["f1", "f2", "both"])
        let there = SyncState.started(.of([.sync("b", "Trains", videos: ["2", "4"], collections: ["y"]), .sync("d", "Boats", videos: ["5"])], favorites: ["f3", "both"]), device: other)

        // Act
        let preview = try preview(decide(here, [DeviceSet(other, there)]))

        // Assert
        #expect(preview.here == SyncCounts(presets: 2, favorites: 3))
        #expect(preview.cloud == SyncCounts(presets: 2, favorites: 2))
        #expect(!preview.othersInMyLibrary)
        let cloud = try #require(preview.outcomes[.useCloud]).here
        #expect(cloud.presetsRemoved == ["Cars"] && cloud.presetsAdded == ["Boats"] && cloud.presetsJoined == ["Trains"])
        #expect(cloud.videosRemoved == 1 && cloud.videosAdded == 1 && cloud.collectionsRemoved == 1 && cloud.collectionsAdded == 1)
        #expect(cloud.videosRemovedByPreset == ["b": 1])
        #expect(cloud.favoritesRemoved == 2 && cloud.favoritesAdded == 1)
        let device = try #require(preview.outcomes[.useDevice]).elsewhere
        #expect(device.presetsRemoved == ["Boats"] && device.presetsAdded == ["Cars"] && device.favoritesRemoved == 1 && device.favoritesAdded == 2)
        let merge = try #require(preview.outcomes[.merge])
        #expect(merge.here.presetsAdded == ["Boats"] && merge.here.favoritesAdded == 1 && merge.here.videosAdded == 1)
        #expect(merge.elsewhere.presetsAdded == ["Cars"] && merge.elsewhere.favoritesAdded == 2)
    }

    @Test
    func anAnswer_onlyFitsWhatWasShown() throws {
        let lists = SyncLists.of([.sync("a", "Cars", videos: ["1"], selected: true), .sync("b", "Boats", videos: ["2"])], favorites: ["f"])
        let cloud = SyncState.started(.of(favorites: ["g"]), device: other)
        let basis = try preview(decide(lists, [DeviceSet(other, cloud)])).basis

        // Another preset playing, or a page that was only written again, is no difference
        var selected = lists
        selected.presets[0].isSelected = false
        selected.presets[1].isSelected = true
        #expect(try preview(decide(selected, [DeviceSet(other, cloud, kind: "iPhone")])).basis == basis)

        var renamed = lists
        renamed.presets[0].name = "Cars 2"
        #expect(try preview(decide(renamed, [DeviceSet(other, cloud)])).basis != basis)
        var more = cloud
        more.remove(.favorite("g"))
        #expect(try preview(decide(lists, [DeviceSet(other, more)])).basis != basis)
    }

    @Test
    func seeds_areRecognised() {
        #expect(SyncLists.nothing.isNothing)
        #expect(SyncLists.of([.alf(), .sync("c", "Current")]).isNothing)
        #expect(!SyncLists.of([.alf()], favorites: ["f"]).isNothing)
        #expect(!SyncLists.of([.sync("c", "Current", collections: ["avgeeks"])]).isNothing)
        #expect(!SyncLists.of([.sync("a", "ALF", videos: [SyncSeed.alfVideo, "more"])]).isNothing)
        #expect(!SyncLists.of([.sync(SyncSeed.alfID, "My ALF", videos: [SyncSeed.alfVideo])]).isNothing)
    }
}
