import Testing
import Foundation
@testable import LATV

/// Data saved by version 1.1, which is what App Store users have, must keep loading unchanged.
///
/// The favorites, presets and legacy identifier fixtures were written by the 1.1 code (commit 01e1159).
/// Do not edit or regenerate them. If one of these tests fails, an update would lose people's data.
@MainActor
struct StoredDataCompatibilityTests {
    private let storage: TestDefaults
    
    init() throws {
        storage = try TestDefaults()
    }
    
    private func storedJSON(_ key: String) throws -> NSArray {
        let data = try #require(storage.defaults.data(forKey: key))
        return try #require(try JSONSerialization.jsonObject(with: data) as? NSArray)
    }
    
    private func storeSettings() throws {
        let object = try JSONSerialization.jsonObject(with: Fixture.data("settings_1_1"))
        let settings = try #require(object as? [String: Any])
        settings.forEach { storage.defaults.set($0.value, forKey: $0.key) }
    }
    
    // MARK: - Favorites
    
    @Test
    func favorites_loadUnchanged() throws {
        try storage.store(fixture: "favorites_1_1", forKey: FavoritesManager.favoritesKey)
        
        let favorites = FavoritesManager(defaults: storage.defaults).favorites
        
        // Newest first; favorites from before dates were saved come last
        #expect(favorites.map(\.identifier) == ["Newest-Item", "000526", "old-no-date"])
        #expect(favorites.map(\.collection) == ["prelinger", "avgeeks", "prelinger"])
        #expect(favorites.map(\.title) == ["Newest", "Café \"Ad\" 📺", "Saved before dates"])
        #expect(favorites.map { $0.metadata.metadata?.description } == ["", "Line 1\nLine 2 <b>bold</b>", "D"])
        #expect(favorites.map(\.videoURL.absoluteString) == [
            "https://archive.org/download/Newest-Item/Part%201%20%231.mp4",
            "https://archive.org/download/000526/000526.ia.mp4",
            "https://archive.org/download/old-no-date/a%20b.mp4"
        ])
        #expect(favorites.map(\.startPosition) == [0, 42.5, 1234.5678])
        #expect(favorites.map { $0.addedToFavoritesAt?.timeIntervalSinceReferenceDate } == [773_100_000, 773_000_000.25, nil])
    }
    
    @Test
    func favorites_areSavedInTheSameFormat() throws {
        // Arrange
        let key = FavoritesManager.favoritesKey
        try storage.store(fixture: "favorites_1_1", forKey: key)
        let original = try storedJSON(key)
        let manager = FavoritesManager(defaults: storage.defaults)
        
        // Act - two saves that leave the list as it was
        manager.addFavorite(.test("temporary"))
        manager.removeFavorite(.test("temporary"))
        
        // Assert - same entries, field for field, now in display order
        let saved = try storedJSON(key)
        #expect(saved == [original[1], original[0], original[2]] as NSArray)
    }
    
    // MARK: - Presets
    
    @Test
    func presets_loadUnchanged() throws {
        // Arrange
        let key = HomeFeedPreferences.presetsKey
        try storage.store(fixture: "presets_1_1", forKey: key)
        try storeSettings()
        
        // Act - launch, then open Settings
        let preferences = HomeFeedPreferences(defaults: storage.defaults)
        preferences.migrateToPresets()
        
        // Assert
        let presets = preferences.getAllPresets()
        #expect(presets.map(\.name) == ["Current", "ALF", "Empty"])
        #expect(presets.map(\.enabledCollections) == [["avgeeks", "prelinger"], [], []])
        #expect(presets.map { $0.savedIdentifiers.map(\.identifier) } == [
            ["ALF-The-Complete-Series", "prelinger_ad/1"], ["ALF-The-Complete-Series"], []
        ])
        #expect(presets.first?.savedIdentifiers.map(\.title) == ["ALF - The Complete Series", "Café “Ad” 📺"])
        #expect(presets.first?.savedIdentifiers.map(\.fileCount) == [311, 1])
        #expect(preferences.getSelectedPreset()?.id == "C7A7FFDA-E610-41A8-B75C-ABB0773532E8")
        #expect(storage.defaults.data(forKey: key) == (try Fixture.data("presets_1_1")))
    }
    
    @Test
    func presets_areSavedInTheSameFormat() throws {
        // Arrange
        let key = HomeFeedPreferences.presetsKey
        try storage.store(fixture: "presets_1_1", forKey: key)
        let original = try storedJSON(key)
        let preferences = HomeFeedPreferences(defaults: storage.defaults)
        
        // Act - two saves that leave the presets as they were
        preferences.addPreset(.test("temporary"))
        preferences.deletePreset(withId: "temporary")
        
        // Assert
        #expect(try storedJSON(key) == original)
    }
    
    // MARK: - Lists From iCloud
    
    /// Lists that sync has made are saved in the same formats, so every released version can read them.
    @Test
    func listsMadeBySync_areReadLikeAnyOther() throws {
        // Arrange - what a new device gets from one that has the lists of 1.1
        let decoder = JSONDecoder()
        let original = SyncLists(presets: try decoder.decode([FeedPreset].self, from: Fixture.data("presets_1_1")),
                                 favorites: try decoder.decode([StoredFavorite].self, from: Fixture.data("favorites_1_1")))
        let lists = SyncState.started(original, device: "device00").lists(keeping: .nothing)
        
        // Act
        storage.defaults.set(try JSONEncoder().encode(lists.presets), forKey: HomeFeedPreferences.presetsKey)
        storage.defaults.set(try JSONEncoder().encode(lists.favorites), forKey: FavoritesManager.favoritesKey)
        let favorites = FavoritesManager(defaults: storage.defaults).favorites
        let preferences = HomeFeedPreferences(defaults: storage.defaults)
        
        // Assert - everything but the descriptions, which are not synced
        #expect(favorites.map(\.identifier) == ["Newest-Item", "000526", "old-no-date"])
        #expect(favorites.map(\.title) == ["Newest", "Café \"Ad\" 📺", "Saved before dates"])
        #expect(favorites.map(\.startPosition) == [0, 42.5, 1234.5678])
        #expect(favorites.map { $0.addedToFavoritesAt?.timeIntervalSinceReferenceDate } == [773_100_000, 773_000_000.25, nil])
        #expect(favorites.map { $0.metadata.metadata?.description } == ["", "", ""])
        #expect(preferences.getAllPresets().map(\.name) == original.presets.map(\.name))
        #expect(preferences.getAllPresets().map(\.enabledCollections) == original.presets.map(\.enabledCollections))
        #expect(preferences.getAllPresets().map { $0.savedIdentifiers.map(\.identifier) } == original.presets.map { $0.savedIdentifiers.map(\.identifier) })
        // The same fields as before, and no others
        func fields(_ data: Data?) throws -> Set<String> {
            let list = try JSONSerialization.jsonObject(with: try #require(data)) as? [[String: Any]]
            return Set(list?.flatMap(\.keys) ?? [])
        }
        #expect(try fields(storage.defaults.data(forKey: HomeFeedPreferences.presetsKey)) == fields(Fixture.data("presets_1_1")))
        #expect(try fields(storage.defaults.data(forKey: FavoritesManager.favoritesKey)) == fields(Fixture.data("favorites_1_1")))
        #expect(storage.defaults.object(forKey: SavedList.backupKey(for: FavoritesManager.favoritesKey)) == nil)
    }
    
    // MARK: - Settings
    
    @Test
    func settings_loadUnchanged() throws {
        try storage.store(fixture: "presets_1_1", forKey: HomeFeedPreferences.presetsKey)
        try storeSettings()
        
        let preferences = HomeFeedPreferences(defaults: storage.defaults)
        let playback = PlaybackPreferences(defaults: storage.defaults)
        
        #expect(!preferences.shouldUseDefaultCollections())
        #expect(preferences.getEnabledCollections() == ["avgeeks", "prelinger"])
        #expect(playback.alwaysStartAtBeginning)
        #expect(!playback.showBufferIndicators) // added after 1.1, so off
    }
    
    @Test
    func selectionPools_continueWhereTheyWere() throws {
        // Arrange - one item has not been played yet in this round
        try storage.store(fixture: "presets_1_1", forKey: HomeFeedPreferences.presetsKey)
        try storeSettings()
        let service = IdentifierSelectionService(
            defaults: storage.defaults,
            preferences: HomeFeedPreferences(defaults: storage.defaults),
            database: .shared
        )
        
        // Act
        let selected = service.selectRandomIdentifier(from: [], collections: [])
        
        // Assert
        #expect(selected == ArchiveIdentifier(identifier: "prelinger_ad/1", collection: "prelinger"))
        #expect(storage.defaults.stringArray(forKey: "IdentifierSelectionAvailablePool") == [])
        #expect(storage.defaults.stringArray(forKey: "IdentifierSelectionUsedPool")?.count == 4)
    }
    
    // MARK: - Versions Before Presets
    
    @Test
    func legacyIdentifiers_becomeTheCurrentPreset() throws {
        // Arrange
        try storage.store(fixture: "legacy_identifiers_pre_presets", forKey: HomeFeedPreferences.legacyIdentifiersKey)
        storage.defaults.set(false, forKey: HomeFeedPreferences.useDefaultKey)
        storage.defaults.set(["avgeeks", "prelinger"], forKey: HomeFeedPreferences.enabledCollectionsKey)
        
        // Act
        let preferences = HomeFeedPreferences(defaults: storage.defaults)
        preferences.migrateToPresets()
        
        // Assert
        #expect(preferences.getAllPresets().map(\.name) == ["Current", "ALF"])
        let current = try #require(preferences.getSelectedPreset())
        #expect(current.name == "Current")
        #expect(current.enabledCollections == ["avgeeks", "prelinger"])
        #expect(current.savedIdentifiers.map(\.title) == ["ALF - The Complete Series", "Café “Ad” 📺"])
        #expect(current.savedIdentifiers.map(\.fileCount) == [311, 1])
        #expect(storage.defaults.data(forKey: HomeFeedPreferences.legacyIdentifiersKey) == (try Fixture.data("legacy_identifiers_pre_presets")))
    }
    
    @Test
    func freshInstall_usesDefaults() throws {
        let preferences = HomeFeedPreferences(defaults: storage.defaults)
        
        #expect(preferences.shouldUseDefaultCollections())
        #expect(preferences.getEnabledCollections() == nil)
        #expect(preferences.getAllPresets().isEmpty)
        #expect(!PlaybackPreferences(defaults: storage.defaults).alwaysStartAtBeginning)
    }
}
