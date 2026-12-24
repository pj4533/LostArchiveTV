import Testing
import Foundation
@testable import LATV

@MainActor
struct PresetManagerTests {
    
    // MARK: - Adding and Removing Identifiers
    
    @Test
    func addDuplicateIdentifier_isRejectedWithoutEvent() throws {
        // Arrange
        let harness = try PresetHarness(presets: [
            .test("P", identifiers: [.test("existing")], selected: true)
        ])
        
        // Act - a different id, but the same archive.org identifier
        let added = harness.manager.addIdentifier(.test("different-id", identifier: "existing"))
        
        // Assert
        #expect(!added)
        #expect(harness.events.isEmpty)
        #expect(harness.savedPreset("P")?.savedIdentifiers.map(\.id) == ["existing"])
    }
    
    @Test
    func removeNonExistentIdentifier_isRejectedWithoutEvent() throws {
        // Arrange
        let harness = try PresetHarness(presets: [.test("P", selected: true)])
        
        // Act
        let removed = harness.manager.removeIdentifier(withId: "missing")
        
        // Assert
        #expect(!removed)
        #expect(harness.events.isEmpty)
    }
    
    @Test
    func addIdentifier_withoutAnyPreset_isRejectedWithoutEvent() throws {
        // Arrange
        let harness = try PresetHarness()
        
        // Act
        let added = harness.manager.addIdentifier(.test("A"))
        
        // Assert
        #expect(!added)
        #expect(harness.events.isEmpty)
        #expect(harness.manager.currentPreset == nil)
    }
    
    // MARK: - Collections and Preset Switching
    
    @Test
    func addPreset_keepsItsOwnCollections_notThoseOfOtherPresets() throws {
        // Arrange - A is modified and then B is selected
        let harness = try PresetHarness(presets: [
            .test("A", collections: ["a1", "a2"], selected: true),
            .test("B", collections: ["b1"])
        ])
        harness.preferences.updatePreset(.test("A", collections: ["a1", "a2", "a3"], selected: true))
        harness.manager.setSelectedPreset(.test("B", collections: ["b1"]))
        
        // Act
        harness.preferences.addPreset(.test("Empty", collections: []))
        harness.preferences.addPreset(.test("New", collections: ["n1"]))
        
        // Assert
        #expect(harness.savedPreset("Empty")?.enabledCollections == [])
        #expect(harness.savedPreset("New")?.enabledCollections == ["n1"])
        #expect(harness.savedPreset("A")?.enabledCollections == ["a1", "a2", "a3"])
    }
    
    @Test
    func switchBetweenPresets_updatesCurrentPresetAndCollections() throws {
        // Arrange
        let presetA = FeedPreset.test("A", collections: ["a1", "a2"], identifiers: [.test("inA")], selected: true)
        let presetB = FeedPreset.test("B", collections: ["b1", "b2", "b3"])
        let harness = try PresetHarness(presets: [presetA, presetB])
        harness.preferences.setUseDefaultCollections(false)
        
        // Act & Assert
        harness.manager.setSelectedPreset(presetB)
        #expect(harness.manager.currentPreset?.id == "B")
        #expect(harness.manager.identifiers.isEmpty)
        #expect(harness.preferences.getEnabledCollections() == ["b1", "b2", "b3"])
        
        harness.manager.setSelectedPreset(presetA)
        #expect(harness.manager.currentPreset?.id == "A")
        #expect(harness.manager.identifiers.map(\.id) == ["inA"])
        #expect(harness.preferences.getEnabledCollections() == ["a1", "a2"])
        
        #expect(harness.events == [.presetChanged(presetB), .presetChanged(presetA)])
        #expect(harness.publishedPresetIds == ["A", "B", "A"])
    }
    
    @Test
    func enabledCollections_persistPerPreset() throws {
        // Arrange
        let harness = try PresetHarness(presets: [
            .test("A", collections: ["a1"], selected: true),
            .test("B", collections: ["b1", "b2"])
        ])
        
        // Act - change A, switch to B, change B
        harness.preferences.updatePreset(.test("A", collections: ["a1", "a2", "a3"], selected: true))
        harness.manager.setSelectedPreset(.test("B", collections: ["b1", "b2"]))
        harness.preferences.updatePreset(.test("B", collections: ["b1"], selected: true))
        
        // Assert
        #expect(harness.savedPreset("A")?.enabledCollections == ["a1", "a2", "a3"])
        #expect(harness.savedPreset("B")?.enabledCollections == ["b1"])
        #expect(harness.presetsAfterRelaunch().filter(\.isSelected).map(\.id) == ["B"])
    }
    
    @Test(arguments: [
        (["First", "ALF"], "ALF"),
        (["First", "Second"], "First")
    ])
    func deleteSelectedPreset_selectsAnother(remaining: [String], expected: String) throws {
        // Arrange
        let harness = try PresetHarness(presets: remaining.map { .test($0) } + [.test("Doomed", selected: true)])
        #expect(harness.manager.currentPreset?.id == "Doomed")
        
        // Act
        harness.preferences.deletePreset(withId: "Doomed")
        
        // Assert
        #expect(harness.manager.getSelectedPreset()?.id == expected)
        #expect(harness.manager.currentPreset?.id == expected)
        #expect(harness.presetsAfterRelaunch().map(\.id) == remaining)
    }
    
    @Test
    func deleteLastPreset_leavesNoneSelected() throws {
        // Arrange
        let harness = try PresetHarness(presets: [.test("Only", selected: true)])
        
        // Act
        harness.preferences.deletePreset(withId: "Only")
        
        // Assert
        #expect(harness.manager.getSelectedPreset() == nil)
        #expect(harness.manager.currentPreset == nil)
        #expect(harness.presetsAfterRelaunch().isEmpty)
    }
    
    @Test
    func rapidPresetSwitching_leavesExactlyOneSelected() async throws {
        // Arrange
        let presets = (0..<5).map { FeedPreset.test("P\($0)", collections: ["c\($0)"], selected: $0 == 0) }
        let harness = try PresetHarness(presets: presets)
        let manager = harness.manager
        
        // Act - 20 switches requested from concurrent tasks
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask { await manager.setSelectedPreset(presets[index % presets.count]) }
            }
        }
        
        // Assert
        #expect(harness.events.count == 20)
        #expect(harness.presetsAfterRelaunch().filter(\.isSelected).map(\.id) == [manager.currentPreset?.id])
        #expect(manager.getSelectedPreset()?.id == manager.currentPreset?.id)
    }
}
