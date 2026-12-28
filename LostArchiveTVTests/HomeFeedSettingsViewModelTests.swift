import Testing
import Foundation
@testable import LATV

@MainActor
@Suite(.serialized)
struct HomeFeedSettingsViewModelTests {
    
    private func makeViewModel(_ harness: PresetHarness) -> HomeFeedSettingsViewModel {
        HomeFeedSettingsViewModel(databaseService: .shared, presetManager: harness.manager)
    }
    
    /// The view model listens to presets on the main queue. Lets everything already sent arrive.
    private func deliverPendingEvents() async {
        for _ in 0..<3 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }
    
    // MARK: - Before the collections have loaded (#190)
    
    enum Change: CaseIterable {
        case create, rename, renameOther, deleteOther, selectAll, deselectAll
    }
    
    /// The view model loads the list of collections in a task, so it is always empty right after init.
    @Test(arguments: Change.allCases)
    func changesBeforeCollectionsLoad_keepThePresetsCollections(change: Change) throws {
        // Arrange
        let harness = try PresetHarness(presets: [
            .test("P", collections: ["avgeeks", "prelinger"], selected: true),
            .test("Other", collections: ["classic_tv"])
        ])
        harness.preferences.setUseDefaultCollections(false)
        let viewModel = makeViewModel(harness)
        #expect(viewModel.collections.isEmpty)
        
        // Act
        switch change {
        case .create: viewModel.createNewPreset(name: "New")
        case .rename, .renameOther:
            viewModel.renamePreset(withId: change == .rename ? "P" : "Other", to: "Renamed")
            #expect(harness.savedPreset(change == .rename ? "P" : "Other")?.name == "Renamed")
        case .deleteOther: viewModel.deletePreset(withId: "Other")
        case .selectAll: viewModel.selectAll()
        case .deselectAll: viewModel.deselectAll()
        }
        
        // Assert
        #expect(harness.savedPreset("P")?.enabledCollections == ["avgeeks", "prelinger"])
        #expect(harness.savedPreset("Other")?.enabledCollections == (change == .deleteOther ? nil : ["classic_tv"]))
        if change == .create {
            // A new preset starts as a copy of the current one
            #expect(harness.preferences.getSelectedPreset()?.name == "New")
            #expect(harness.preferences.getSelectedPreset()?.enabledCollections == ["avgeeks", "prelinger"])
        }
    }
    
    // MARK: - After the collections have loaded
    
    /// Another window or device can change a preset while the screen that renames it is open.
    @Test
    func renaming_changesOnlyTheName() async throws {
        let harness = try PresetHarness(presets: [.test("P", collections: ["avgeeks"], selected: true)])
        let viewModel = makeViewModel(harness)
        harness.preferences.updatePreset(.test("P", collections: ["prelinger", "gone"], identifiers: [.test("A")], selected: true))
        
        viewModel.renamePreset(withId: "P", to: "New")
        
        #expect(harness.savedPreset("P")?.name == "New")
        #expect(harness.savedPreset("P")?.enabledCollections == ["prelinger", "gone"])
        #expect(harness.savedPreset("P")?.savedIdentifiers.map(\.id) == ["A"])
    }
    
    /// The screen shows the collections of the preset that it was opened for, whatever happens to the presets meanwhile.
    @Test
    func collectionsScreen_changesItsOwnPreset_whichEverIsSelected() async throws {
        let harness = try PresetHarness(presets: [.test("P", collections: ["prelinger"], selected: true), .test("Q", collections: ["classic_tv"])])
        let viewModel = makeViewModel(harness)
        await viewModel.loadCollections()
        viewModel.editedPresetID = "P"
        
        // From another device: more collections, and another window selects Q
        _ = harness.preferences.replacePresets([.test("P", collections: ["prelinger", "computerchronicles"]), .test("Q", collections: ["classic_tv"], selected: true)])
        harness.manager.reload()
        await deliverPendingEvents()
        #expect(Set(viewModel.collections.filter(\.isEnabled).map(\.name)).isSuperset(of: ["prelinger"]))
        viewModel.toggleCollection("avgeeks")
        
        #expect(Set(harness.savedPreset("P")?.enabledCollections ?? []) == ["prelinger", "computerchronicles", "avgeeks"])
        #expect(harness.savedPreset("Q")?.enabledCollections == ["classic_tv"])
        
        // Deleted elsewhere: nothing else may be changed in its place
        _ = harness.preferences.replacePresets([.test("Q", collections: ["classic_tv"], selected: true)])
        harness.manager.reload()
        await deliverPendingEvents()
        #expect(viewModel.presets.map(\.id) == ["Q"])
        viewModel.toggleCollection("prelinger")
        viewModel.deselectAll()
        #expect(harness.savedPreset("Q")?.enabledCollections == ["classic_tv"])
        #expect(harness.presetsAfterRelaunch().count == 1)
    }
    
    @Test
    func togglingACollection_changesOnlyThatOne() async throws {
        let harness = try PresetHarness(presets: [.test("P", collections: ["prelinger", "gone"], selected: true)])
        let viewModel = makeViewModel(harness)
        await viewModel.loadCollections()
        
        viewModel.toggleCollection("avgeeks")
        #expect(Set(harness.savedPreset("P")?.enabledCollections ?? []) == ["avgeeks", "prelinger", "gone"])
        
        viewModel.toggleCollection("prelinger")
        #expect(Set(harness.savedPreset("P")?.enabledCollections ?? []) == ["avgeeks", "gone"])
    }
    
    /// The + button and the identifiers screen change the same preset while Settings is open.
    @Test
    func togglingACollection_keepsIdentifiersSavedElsewhere() async throws {
        let harness = try PresetHarness(presets: [.test("P", collections: ["prelinger"], selected: true)])
        let viewModel = makeViewModel(harness)
        await viewModel.loadCollections()
        
        harness.manager.addIdentifier(.test("A"))
        viewModel.toggleCollection("avgeeks")
        
        #expect(harness.savedPreset("P")?.savedIdentifiers.map(\.id) == ["A"])
    }
    
    // MARK: - Use Default (#191)
    
    @Test
    func openingSettings_keepsUseDefaultOn() async throws {
        // Arrange
        let harness = try PresetHarness(presets: [.test("P", collections: ["prelinger"], selected: true)])
        harness.preferences.setUseDefaultCollections(true)
        
        // Act - open Settings and change something else
        let viewModel = makeViewModel(harness)
        await viewModel.loadCollections()
        await deliverPendingEvents()
        #expect(viewModel.useDefaultCollections)
        viewModel.renamePreset(withId: "P", to: "New")
        harness.manager.addIdentifier(.test("A"))
        await deliverPendingEvents()
        
        // Assert
        #expect(viewModel.useDefaultCollections)
        #expect(harness.preferences.shouldUseDefaultCollections())
    }
    
    @Test
    func choosingAPreset_turnsUseDefaultOff() async throws {
        let harness = try PresetHarness(presets: [.test("P", selected: true), .test("Q")])
        harness.preferences.setUseDefaultCollections(true)
        let viewModel = makeViewModel(harness)
        
        viewModel.selectPreset(withId: "Q")
        await deliverPendingEvents()
        
        #expect(!viewModel.useDefaultCollections)
        #expect(!harness.preferences.shouldUseDefaultCollections())
        #expect(harness.preferences.getSelectedPreset()?.id == "Q")
    }
    
    // MARK: - Excluded collections (#158)
    
    @Test
    func selectAll_leavesOutCollectionsTheAppExcludes() async throws {
        // Arrange
        let all = try DatabaseService.shared.loadCollections()
        let excluded = Set(all.filter(\.excluded).map(\.name))
        try #require(excluded.contains("adultvhs"))
        let harness = try PresetHarness(presets: [.test("P", collections: [], selected: true)])
        let viewModel = makeViewModel(harness)
        await viewModel.loadCollections()
        
        // Act
        viewModel.selectAll()
        
        // Assert
        let enabled = Set(harness.savedPreset("P")?.enabledCollections ?? [])
        #expect(enabled == Set(all.map(\.name)).subtracting(excluded))
    }
    
    /// Turning one on by hand is still the user's choice.
    @Test
    func selectAll_keepsAnExcludedCollectionTheUserTurnedOn() async throws {
        let harness = try PresetHarness(presets: [.test("P", collections: [], selected: true)])
        let viewModel = makeViewModel(harness)
        await viewModel.loadCollections()
        
        viewModel.toggleCollection("movie_trailers_picfixer")
        viewModel.selectAll()
        #expect(harness.savedPreset("P")?.enabledCollections.contains("movie_trailers_picfixer") == true)
        
        viewModel.deselectAll()
        #expect(harness.savedPreset("P")?.enabledCollections == [])
    }
}
