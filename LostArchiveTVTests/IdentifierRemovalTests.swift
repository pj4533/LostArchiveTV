import Testing
import Foundation
@testable import LATV

@MainActor
struct IdentifierRemovalTests {
    
    /// "Other" is selected, so these cover removing from a preset that is only being viewed.
    private func makeHarness() throws -> PresetHarness {
        try PresetHarness(presets: [
            .test("Other", selected: true),
            .test("Viewed", identifiers: [.test("A"), .test("B")])
        ])
    }
    
    @Test
    func removeIdentifierFromSpecificPreset_removesOnlyThatOne() throws {
        let harness = try makeHarness()
        
        #expect(harness.manager.removeIdentifier(withId: "A", fromPresetWithId: "Viewed"))
        
        #expect(harness.savedPreset("Viewed")?.savedIdentifiers.map(\.id) == ["B"])
    }
    
    @Test
    func removeIdentifierFromSpecificPreset_sendsCorrectEvent() throws {
        let harness = try makeHarness()
        
        harness.manager.removeIdentifier(withId: "A", fromPresetWithId: "Viewed")
        
        #expect(harness.events == [.identifierRemoved(id: "A", presetId: "Viewed")])
    }
    
    @Test
    func identifiersSettingsViewModel_removesFromViewedPreset() throws {
        let harness = try makeHarness()
        let preset = try #require(harness.savedPreset("Viewed"))
        let viewModel = IdentifiersSettingsViewModel(preset: preset, presetManager: harness.manager)
        #expect(viewModel.identifiers.map(\.id) == ["A", "B"])
        
        viewModel.removeIdentifier("A")
        
        #expect(viewModel.identifiers.map(\.id) == ["B"])
        #expect(harness.savedPreset("Viewed")?.savedIdentifiers.map(\.id) == ["B"])
    }
    
    @Test
    func identifiersSettingsViewModel_reloadsAfterRemovalElsewhere() throws {
        let harness = try makeHarness()
        let preset = try #require(harness.savedPreset("Viewed"))
        let viewModel = IdentifiersSettingsViewModel(preset: preset, presetManager: harness.manager)
        
        harness.manager.removeIdentifier(withId: "A", fromPresetWithId: "Viewed")
        viewModel.loadIdentifiers()
        
        #expect(viewModel.identifiers.map(\.id) == ["B"])
    }
}
