import Testing
import Foundation
@testable import LATV

/// Issue #192: videos saved before presets existed must become a preset, whatever feed the user has chosen.
struct LegacyIdentifierMigrationTests {
    private let storage: TestDefaults
    private static let legacyTitles = ["ALF - The Complete Series", "Café “Ad” 📺"]
    
    init() throws {
        storage = try TestDefaults()
        try storage.store(fixture: "legacy_identifiers_pre_presets", forKey: HomeFeedPreferences.legacyIdentifiersKey)
    }
    
    /// Starts the app and opens Settings, `times` times.
    private func launch(times: Int = 1) -> HomeFeedPreferences {
        for _ in 1..<times {
            HomeFeedPreferences(defaults: storage.defaults).migrateToPresets()
        }
        let preferences = HomeFeedPreferences(defaults: storage.defaults)
        preferences.migrateToPresets()
        return preferences
    }
    
    private func legacyPresets(in preferences: HomeFeedPreferences) -> [FeedPreset] {
        preferences.getAllPresets().filter { $0.savedIdentifiers.map(\.title) == Self.legacyTitles }
    }
    
    @Test(arguments: [1, 3])
    func inDefaultMode_theyBecomeAPresetOnce(launches: Int) {
        storage.defaults.set(["prelinger"], forKey: HomeFeedPreferences.enabledCollectionsKey)
        
        let preferences = launch(times: launches)
        
        #expect(legacyPresets(in: preferences).map(\.enabledCollections) == [["prelinger"]])
        #expect(preferences.getAllPresets().count == 2) // and ALF
        #expect(preferences.shouldUseDefaultCollections())
        #expect(preferences.getEnabledCollections() == nil)
    }
    
    /// What 1.1 left behind for someone who used the default feed.
    @Test(arguments: [true, false])
    func after1_1SkippedThem_theyAreAddedWithoutChangingTheFeed(useDefault: Bool) throws {
        // Arrange
        let alf = FeedPreset(name: "ALF", enabledCollections: [], savedIdentifiers: [
            .test("ALF-The-Complete-Series")
        ], isSelected: true)
        storage.defaults.set(try JSONEncoder().encode([alf]), forKey: HomeFeedPreferences.presetsKey)
        storage.defaults.set(true, forKey: HomeFeedPreferences.hasAddedALFPresetKey)
        storage.defaults.set(useDefault, forKey: HomeFeedPreferences.useDefaultKey)
        
        // Act
        let preferences = launch(times: 2)
        
        // Assert
        #expect(legacyPresets(in: preferences).count == 1)
        #expect(preferences.getAllPresets().count == 2)
        #expect(preferences.getSelectedPreset()?.id == alf.id)
        #expect(preferences.shouldUseDefaultCollections() == useDefault)
    }
    
    /// The fixture's first preset is what 1.1 made from the same identifiers.
    @Test(arguments: [true, false])
    func after1_1MigratedThem_nothingIsAdded(renamed: Bool) throws {
        // Arrange - the user has since removed a video, and perhaps renamed the preset
        var presets = try JSONDecoder().decode([FeedPreset].self, from: Fixture.data("presets_1_1"))
        presets[0].savedIdentifiers.removeFirst()
        if renamed { presets[0].name = "Mine" }
        let stored = try JSONEncoder().encode(presets)
        storage.defaults.set(stored, forKey: HomeFeedPreferences.presetsKey)
        storage.defaults.set(true, forKey: HomeFeedPreferences.hasAddedALFPresetKey)
        storage.defaults.set(false, forKey: HomeFeedPreferences.useDefaultKey)
        
        // Act
        let preferences = launch(times: 2)
        
        // Assert
        #expect(preferences.getAllPresets().map(\.id) == presets.map(\.id))
        #expect(storage.defaults.data(forKey: HomeFeedPreferences.presetsKey) == stored)
    }
    
    @Test(arguments: [true, false])
    func deletingTheMigratedPreset_isFinal(useDefault: Bool) throws {
        storage.defaults.set(useDefault, forKey: HomeFeedPreferences.useDefaultKey)
        let preferences = launch()
        let migrated = try #require(legacyPresets(in: preferences).first)
        
        preferences.deletePreset(withId: migrated.id)
        
        #expect(legacyPresets(in: launch(times: 2)).isEmpty)
    }
}
