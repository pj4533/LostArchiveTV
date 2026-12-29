import Combine
import Foundation
import Testing
@testable import LATV

/// What the stores tell sync, and how they take over lists that sync has made.
@MainActor
final class SyncedStoresTests {
    private let storage: TestDefaults
    private var removals: [SyncRemoval] = []
    private var changes = 0

    init() throws { storage = try TestDefaults() }

    private func presets(_ presets: [FeedPreset]) throws -> PresetHarness {
        let harness = try PresetHarness(presets: presets)
        harness.preferences.onUserRemoval = { [weak self] in self?.removals += $0 }
        harness.preferences.onUserChange = { [weak self] in self?.changes += 1 }
        return harness
    }

    private func favorites(_ stored: [StoredFavorite]) throws -> FavoritesManager {
        storage.defaults.set(try JSONEncoder().encode(stored), forKey: FavoritesManager.favoritesKey)
        let manager = FavoritesManager(defaults: storage.defaults)
        manager.onUserRemoval = { [weak self] in self?.removals += $0 }
        manager.onUserChange = { [weak self] in self?.changes += 1 }
        return manager
    }

    // MARK: - Telling

    @Test
    func everyRemovalByTheUser_isNamed() throws {
        let harness = try presets([.sync("p", "P", videos: ["v", "w"], collections: ["a", "b", "c"], selected: true), .sync("q", "Q")])
        let viewModel = HomeFeedSettingsViewModel(databaseService: .shared, presetManager: harness.manager)

        harness.manager.removeIdentifier(withId: "v", fromPresetWithId: "p")
        harness.preferences.setCollections(on: [], off: ["a"], inPreset: "p")
        harness.preferences.setCollections(on: ["d"], off: ["b", "unknown"], inPreset: "p")
        viewModel.deletePreset(withId: "q")

        #expect(removals == [.video("v", preset: "p"), .collection("a", preset: "p"), .collection("b", preset: "p"), .preset("q")])
        #expect(changes == 4)
        #expect(harness.savedPreset("p")?.enabledCollections == ["c", "d"])
        #expect(harness.savedPreset("p")?.videoNames == ["w"])
    }

    @Test
    func additionsAndNames_areChangesOnly() throws {
        let harness = try presets([.sync("p", "P", selected: true)])

        harness.manager.addIdentifier(.sync("v"))
        harness.preferences.setCollections(on: ["a"], off: [], inPreset: "p")
        harness.preferences.renamePreset(withId: "p", to: "New")
        harness.preferences.addPreset(.sync("q", "Q"))
        #expect(changes == 4)

        // None of these is anything new
        harness.manager.addIdentifier(.sync("v"))
        harness.preferences.setCollections(on: ["a"], off: [], inPreset: "p")
        harness.preferences.renamePreset(withId: "p", to: "New")
        harness.manager.removeIdentifier(withId: "unknown")
        harness.preferences.deletePreset(withId: "unknown")
        harness.manager.setSelectedPreset(.sync("q", "Q"))
        #expect(changes == 4)
        #expect(removals.isEmpty)
    }

    /// Reported as the user's, these would be deleted on every device or bring deleted things back.
    @Test
    func whatTheAppDoesByItself_isNoChangeOfTheUser() throws {
        let harness = try presets([.sync("p", "P", selected: true)])

        harness.preferences.migrateToPresets()
        #expect(harness.preferences.getAllPresets().map(\.id) == ["p", SyncSeed.alfID])
        _ = harness.preferences.replacePresets([.sync("other", "Other")])
        harness.preferences.replaceStoredData(nil)
        #expect(harness.preferences.getAllPresets().isEmpty)

        let favorites = try favorites([.sync("a"), .sync("b")])
        _ = favorites.apply([.sync("b")])
        favorites.replaceStoredData(Data("[]".utf8))

        #expect(changes == 0)
        #expect(removals.isEmpty)
    }

    @Test
    func hearts_areToldAfterTheyWereSaved() throws {
        let favorites = try favorites([.sync("a")])
        var stored: [Int] = []
        favorites.onUserRemoval = { [storage] removed in
            #expect(removed == [.favorite("a")])
            stored.append(FavoritesManager(defaults: storage.defaults).favorites.count)
        }

        favorites.removeFavorite(try #require(favorites.favorites.first))
        favorites.removeFavorite(.test("unknown"))
        favorites.addFavorite(.test("b"))
        favorites.addFavorite(.test("b"))

        #expect(stored == [0])
        #expect(changes == 2)
    }

    // MARK: - Taking over

    @Test
    func replacingPresets_savesOnlyWhatIsDifferent_andKeepsOneSelected() throws {
        let harness = try presets([.sync("p", "P", videos: ["v"], selected: true), .sync("q", "Q")])
        let before = harness.preferences.storedPresets

        #expect(harness.preferences.replacePresets(harness.preferences.getAllPresets()))
        #expect(harness.preferences.storedPresets == before)

        // FeedPreset's == only looks at the id
        #expect(harness.preferences.replacePresets([.sync("p", "P", videos: ["v", "w"]), .sync("q", "Q")]))
        // Before anything is loaded again, which would select one too
        let stored = try JSONDecoder().decode([FeedPreset].self, from: try #require(harness.preferences.storedPresets))
        #expect(stored.filter(\.isSelected).map(\.id) == ["p"])
        #expect(harness.savedPreset("p")?.videoNames == ["v", "w"])
        #expect(harness.preferences.replacePresets([]))
        #expect(harness.presetsAfterRelaunch().isEmpty)
    }

    @Test
    func reloading_showsNewContentOfTheSamePreset() throws {
        let harness = try presets([.sync("p", "P", videos: ["v"], selected: true)])
        let model = IdentifiersSettingsViewModel(preset: try #require(harness.savedPreset("p")), presetManager: harness.manager)
        let selection = PresetSelectionViewModel(presetManager: harness.manager)
        _ = harness.preferences.replacePresets([.sync("p", "P", videos: ["v", "w"], selected: true), .sync("q", "Q")])

        harness.manager.reload()

        #expect(harness.manager.identifiers.map(\.identifier) == ["v", "w"])
        #expect(model.identifiers.map(\.identifier) == ["v", "w"])
        #expect(selection.presets.map(\.id) == ["p", "q"])
        #expect(harness.events == [.presetsReplaced])
    }

    @Test
    func applyingFavorites_keepsWhatIsTheSame_andPublishesOnce() throws {
        let favorites = try favorites([.sync("a", date: 3000), .sync("b", date: 2000), .sync("c", date: 1000)])
        let before = favorites.storedData
        let assets = favorites.favorites.map { ObjectIdentifier($0.asset) }
        var published = 0
        let watch = favorites.$favorites.dropFirst().sink { _ in published += 1 }

        #expect(favorites.apply(favorites.storedFavorites))
        #expect(published == 0)
        #expect(favorites.storedData == before)

        #expect(favorites.apply([.sync("new", date: 4000, description: ""), .sync("a", date: 3000), .sync("c", date: 1000)]))
        #expect(published == 1)
        #expect(favorites.favorites.map(\.identifier) == ["new", "a", "c"])
        #expect(favorites.favorites.dropFirst().map { ObjectIdentifier($0.asset) } == [assets[0], assets[2]])
        #expect(FavoritesManager(defaults: storage.defaults).favorites.map(\.identifier) == ["new", "a", "c"])
        withExtendedLifetime(watch) {}
    }

    // MARK: - Presets that are gone

    @Test
    func aPresetThatIsGone_canNotBeSelectedOrFilled() throws {
        let harness = try presets([.sync("p", "P", selected: true)])
        let gone = FeedPreset.sync("gone", "Gone")

        harness.manager.setSelectedPreset(gone)
        #expect(harness.presetsAfterRelaunch().filter(\.isSelected).map(\.id) == ["p"])
        #expect(harness.manager.currentPreset?.id == "p")

        let selection = PresetSelectionViewModel(presetManager: harness.manager)
        let result = selection.saveIdentifierToPreset(preset: gone, identifier: "v", title: "V", collection: "c", fileCount: 1)
        #expect(result == nil)
        #expect(selection.saveIdentifierToPreset(preset: .sync("p", "Old name"), identifier: "v", title: "V", collection: "c", fileCount: 1)?.presetName == "P")
        #expect(selection.saveIdentifierToPreset(preset: .sync("p", "P"), identifier: "v", title: "V", collection: "c", fileCount: 1)?.isDuplicate == true)
        #expect(changes == 1)
    }

    @Test
    func anALFWithTheFixedId_isNotAddedASecondTime() throws {
        let harness = try presets([.alf(SyncSeed.alfID)])
        harness.preferences.migrateToPresets()
        #expect(harness.presetsAfterRelaunch().count == 1)
        #expect(!harness.preferences.alfWasDeleted)
        harness.preferences.deletePreset(withId: SyncSeed.alfID)
        harness.preferences.migrateToPresets()
        #expect(harness.presetsAfterRelaunch().isEmpty)
        #expect(harness.preferences.alfWasDeleted)
    }

    // MARK: - The stand-in for iCloud

    @Test
    func theFolder_isUsedOnlyWhenAsked_andTellsAboutOthers() async throws {
        #expect(FolderCloudStore.folder(in: ["LATV", "-FixedFeed", "x"]) == nil)
        #expect(FolderCloudStore.folder(in: ["LATV", "-SyncFolder"]) == nil)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FolderCloudStore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(FolderCloudStore.folder(in: ["LATV", "-SyncFolder", folder.path])?.path == folder.path)

        let one = FolderCloudStore(folder: folder, interval: .milliseconds(20)), two = FolderCloudStore(folder: folder, interval: .milliseconds(20))
        var heard: [CloudChange] = [], own: [CloudChange] = []
        two.onChange = { heard.append($0) }
        one.onChange = { own.append($0) }
        one.set(Data([1]), forKey: "s1d.key")
        await eventually("The other one hears of it") { heard == [.arrived(keys: ["s1d.key"])] }
        #expect(two.values() == ["s1d.key": Data([1])])
        one.set(nil, forKey: "s1d.key")
        await eventually("The other one hears of it") { heard.count == 2 }
        #expect(two.values().isEmpty)
        #expect(own.isEmpty)
    }
}
