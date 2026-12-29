import Foundation
import Testing
@testable import LATV

struct SyncStateTests {
    private func ticker(_ device: DeviceID, after state: SyncState = SyncState(), days: Double = 0) -> Ticker {
        Ticker(after: state, now: syncTestDate.addingTimeInterval(days * 86_400), device: device)
    }

    /// States with few devices, items and counts, so that they often disagree about the same thing
    private func randomState(_ random: inout SyncRandom) -> SyncState {
        func presence() -> Presence {
            func counts() -> [DeviceID: Int] {
                ["a", "b", "c"].reduce(into: [:]) { if random.chance(50) { $0[$1] = Int.random(in: 1...4, using: &random) } }
            }
            return Presence(added: counts(), removed: counts())
        }
        func stamp() -> Stamp { Stamp(count: Int.random(in: 1...2, using: &random), device: random.chance(50) ? "a" : "b") }
        var state = SyncState()
        for id in ["p", "q"] where random.chance(70) {
            var entry = PresetEntry(name: random.chance(50) ? "One" : "Two", stamp: stamp())
            entry.place = stamp()
            entry.presence = presence()
            for name in ["x", "y"] where random.chance(60) {
                entry.collections[name] = presence()
                entry.videos[name] = Entry(presence: presence(), field: Field(
                    value: SyncedVideo(title: random.chance(50) ? "T" : "U", collection: "c", fileCount: 1), stamp: stamp()))
            }
            state.presets[id] = entry
        }
        for key in ["f", "g"] where random.chance(70) {
            state.favorites[key] = Entry(presence: presence(), field: Field(
                value: SyncedFavorite(title: "T", collection: "c", address: "a", start: 0, date: random.chance(50) ? nil : 5), stamp: stamp()))
        }
        return state
    }

    // MARK: - Joining

    @Test
    func join_givesTheSameInEveryOrderAndHoweverOften() {
        var random = SyncRandom(1)
        for _ in 0..<2000 {
            let (a, b, c) = (randomState(&random), randomState(&random), randomState(&random))
            #expect(a.joined(b) == b.joined(a))
            #expect(a.joined(b).joined(c) == a.joined(b.joined(c)))
            #expect(a.joined(a) == a)
            #expect(a.joined(b).joined(b) == a.joined(b))
        }
    }

    @Test
    func removal_doesNotCoverAnAdditionItHasNotSeen() {
        // Arrange - both devices have added it, and only one addition was seen by the removal
        var removed = Presence(added: ["a": 5])
        removed.remove()

        // Act
        let result = removed.joined(Presence(added: ["a": 5, "b": 1]))

        // Assert - though the other addition looks older
        #expect(removed.isRemoved)
        #expect(result.isPresent)
        #expect(result.added == ["b": 1])
        #expect(removed.joined(Presence(added: ["a": 5])).isRemoved)
    }

    @Test
    func anEditBringsBackADeletedPreset_withItsContents() {
        // Arrange
        let lists = SyncLists.of([.sync("p", "Trains", videos: ["v1"], collections: ["c1"])])
        let known = SyncState.started(lists, device: "a")
        var deleted = known
        deleted.remove(.preset("p"))
        var edited = known
        var ticker = ticker("b", after: known)
        var changed = lists
        changed.presets[0].savedIdentifiers.append(.sync("v2"))

        // Act
        edited.absorb(changed, base: known, incoming: nil, ticker: &ticker, everything: false, seeds: .skipKnown)
        let result = deleted.joined(edited).plainLists

        // Assert
        #expect(deleted.plainLists.presets.isEmpty)
        #expect(result.preset("p")?.videoNames == ["v1", "v2"])
        #expect(result.preset("p")?.enabledCollections == ["c1"])
    }

    @Test(arguments: [-365.0, 365.0])
    func aWrongClock_changesNothing(days: Double) {
        // Arrange - a favorite from a device whose clock is wrong
        let known = SyncState.started(.of(favorites: ["f"]), device: "a", now: syncTestDate.addingTimeInterval(days * 86_400))
        let base = known

        // Act - deleted, hearted again and deleted again by one with the right clock
        var state = known
        state.remove(.favorite("f"))
        #expect(state.joined(known).plainLists.favorites.isEmpty)
        var ticker = ticker("b", after: state)
        state.absorb(.of(favorites: ["f"]), base: state, incoming: nil, ticker: &ticker, everything: false, seeds: .keep)
        #expect(state.joined(base).plainLists.favoriteNames == ["f"])
        state.remove(.favorite("f"))

        // Assert
        #expect(state.joined(known).plainLists.favorites.isEmpty)
    }

    // MARK: - Absorbing

    @Test
    func absorb_neverRemovesAnything() {
        var random = SyncRandom(2)
        for _ in 0..<500 {
            var state = randomState(&random)
            let before = state.plainLists
            let base = randomState(&random)
            let lists = randomState(&random).plainLists
            var ticker = ticker("d", after: state)
            state.absorb(lists, base: base, incoming: random.chance(50) ? randomState(&random) : nil, ticker: &ticker,
                         everything: random.chance(50), seeds: random.chance(50) ? .keep : .skipKnown)
            #expect(SyncChanges(from: before, to: state.plainLists).removals == [])
        }
    }

    /// What the user has deleted must not look like an addition only because another device still has it in its list.
    @Test
    func absorb_doesNotTakeOldItemsForNewOnes() {
        let lists = SyncLists.of([.sync("p", "Trains", videos: ["v"], collections: ["c"])], favorites: ["f"])
        let base = SyncState.started(lists, device: "a")
        for removal in [SyncRemoval.favorite("f"), .preset("p"), .video("v", preset: "p"), .collection("c", preset: "p")] {
            // Known from the last save
            var state = base
            state.remove(removal)
            let expected = state
            var ticker = ticker("b", after: state)
            state.absorb(lists, base: base, incoming: nil, ticker: &ticker, everything: false, seeds: .skipKnown)
            #expect(state == expected)

            // Known from a cycle that was stopped
            state.absorb(lists, base: SyncState(), incoming: base, ticker: &ticker, everything: false, seeds: .skipKnown)
            #expect(state == expected)
        }
    }

    @Test
    func aStaleName_doesNotUndoARename() {
        let lists = SyncLists.of([.sync("p", "Old")])
        let base = SyncState.started(lists, device: "a")
        var renamed = base
        var other = ticker("b", after: base)
        renamed.absorb(.of([.sync("p", "New")]), base: base, incoming: nil, ticker: &other, everything: false, seeds: .keep)

        var state = base.joined(renamed)
        var ticker = ticker("a", after: state)
        state.absorb(lists, base: base, incoming: nil, ticker: &ticker, everything: false, seeds: .keep)

        #expect(state.plainLists.presets.map(\.name) == ["New"])
    }

    // MARK: - Lists

    @Test
    func lists_keepWhatIsNotSynced() {
        // Arrange
        var local = SyncLists.of([.sync("p", "Trains", videos: ["v"], collections: ["z", "a"], selected: true), .sync("q", "Cars", videos: ["w"])])
        local.favorites = [.sync("f", date: 20, description: "Long text"), .sync("g", date: nil)]
        let other = SyncState.started(SyncLists(presets: [.sync("r", "Boats", videos: ["x"], collections: ["b"])], favorites: [.sync("h", date: 30, description: "Not sent")]), device: "b")

        // Act
        let lists = SyncState.started(local, device: "a").joined(other).lists(keeping: local)

        // Assert
        #expect(lists.preset("p")?.enabledCollections == ["z", "a"])
        #expect(lists.presets.filter(\.isSelected).map(\.id) == ["p"])
        #expect(lists.favorites.map(\.identifier) == ["h", "f", "g"])
        #expect(lists.favorites.map(\.description) == ["", "Long text", "Text"])
        #expect(lists.favorites[1].timestamp == local.favorites[0].timestamp)
        #expect(lists.favorites[1].startPosition == 12.345)
    }

    @Test
    func lists_alwaysSelectOnePreset_ifThereIsOne() {
        let state = SyncState.started(.of([.sync("p", "Cars"), .sync("q", "trains "), .alf()]), device: "a")

        // The same one, whatever it is called now
        #expect(state.lists(keeping: .of([.sync("p", "Trains", selected: true)])).presets.filter(\.isSelected).map(\.id) == ["p"])
        // By the name of the one that is gone, else ALF, else the first
        #expect(state.lists(keeping: .of([.sync("x", "Trains", selected: true)])).presets.filter(\.isSelected).map(\.id) == ["q"])
        #expect(state.lists(keeping: .of([.sync("x", "Boats", selected: true)])).presets.filter(\.isSelected).map(\.name) == ["ALF"])
        var withoutALF = state
        withoutALF.remove(.preset(SyncSeed.alfID))
        #expect(withoutALF.plainLists.presets.filter(\.isSelected).map(\.id) == ["p"])
    }

    /// Two devices can each delete one of the last two presets at the same moment.
    @Test
    func lists_canEndWithoutAnyPreset() {
        let state = SyncState.started(.of([.sync("p", "A"), .sync("q", "B")]), device: "a")
        var (one, two) = (state, state)
        one.remove(.preset("p"))
        two.remove(.preset("q"))
        #expect(one.joined(two).lists(keeping: .of([.sync("p", "A", selected: true)])).presets.isEmpty)
    }

    @Test
    func aFavoriteWithoutAUsableAddress_isLeftOut_butNeverTakenAway() {
        let bad = StoredFavorite.sync("bad", address: "")
        let state = SyncState.started(SyncLists(presets: [], favorites: [bad, .sync("good")]), device: "a")
        #expect(state.plainLists.favoriteNames == ["good"])
        #expect(state.lists(keeping: SyncLists(presets: [], favorites: [bad])).favoriteNames == ["bad", "good"])
    }

    // MARK: - Folding

    @Test(arguments: [("a-id", "b-id"), ("b-id", "a-id")])
    func fold_givesTheTargetTheContentsOfBoth(target: String, other: String) {
        // Arrange
        var state = SyncState.started(.of([.sync("a-id", "Trains", videos: ["both", "va"], collections: ["ca"]),
                                           .sync("b-id", "Trains", videos: ["both", "vb"], collections: ["cb"])]), device: "a")
        var ticker = ticker("b", after: state)

        // Act
        state.fold(other, into: target, ticker: &ticker)

        // Assert
        let presets = state.plainLists.presets
        #expect(presets.map(\.id) == [target])
        #expect(Set(presets.first?.videoNames ?? []) == ["both", "va", "vb"])
        #expect(Set(presets.first?.enabledCollections ?? []) == ["ca", "cb"])
    }

    // MARK: - Pages

    /// Released apps look for each item on these pages, so the numbers can never change.
    @Test
    func pageNumbers_areFixed() {
        // FNV-1a of "a" is af63dc4c8601ec8c
        #expect(SyncState.page(of: "a") == 4)
        #expect(SyncState.page(of: "") == 5)
        #expect(SyncState.page(of: "alf-preset") == 6)
        #expect(SyncState.page(of: "ALF-The-Complete-Series") == 6)
        #expect(SyncState.page(of: "Café") == 1)
    }

    @Test
    func pages_joinToTheWholeState() {
        var random = SyncRandom(3)
        for _ in 0..<100 {
            let state = randomState(&random)
            #expect((0..<8).shuffled(using: &random).reduce(SyncState()) { $0.joined(state.page($1)) } == state)
        }
    }

    @Test
    func countsOutsideTheLimit_areInvalid() {
        for count in [-1, SyncState.countLimit + 1] {
            var state = SyncState.started(.of(favorites: ["f"]), device: "a")
            #expect(state.isValid)
            state.favorites["f"]?.presence = Presence(added: [:], removed: ["b": count])
            #expect(!state.isValid)
        }
    }
}
