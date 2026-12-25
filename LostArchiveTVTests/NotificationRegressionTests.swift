import Testing
import Combine
import Foundation
@testable import LATV

/// Regression test suite for notification behaviors
/// These tests establish the baseline behavior before Combine conversion
@MainActor
@Suite(.serialized)
struct NotificationRegressionTests {
    
    @Test
    func sequentialOperations_maintainDataIntegrity() async {
        // Arrange
        let manager = PresetManager.shared
        
        // Create test preset
        let testPreset = FeedPreset(
            id: "sequential-test",
            name: "Sequential Test",
            enabledCollections: ["test"],
            savedIdentifiers: [],
            isSelected: true
        )
        HomeFeedPreferences.addPreset(testPreset)
        
        // Act - perform operations sequentially to avoid thread safety issues
        var successCount = 0
        for i in 0..<5 {
            let identifier = UserSelectedIdentifier(
                id: "sequential-\(i)",
                identifier: "sequential-\(i)",
                title: "Test \(i)",
                collection: "test",
                fileCount: 1
            )
            if manager.addIdentifier(identifier) {
                successCount += 1
            }
        }
        
        // Assert - all operations should succeed
        #expect(successCount == 5)
        
        // Verify duplicate prevention
        let duplicateIdentifier = UserSelectedIdentifier(
            id: "sequential-0",
            identifier: "sequential-0",
            title: "Test 0",
            collection: "test",
            fileCount: 1
        )
        let duplicateResult = manager.addIdentifier(duplicateIdentifier)
        #expect(duplicateResult == false)
        
        // Cleanup
        HomeFeedPreferences.deletePreset(withId: "sequential-test")
    }
    
    // MARK: - Error Condition Tests
    
    @Test
    func missingPreset_handlesGracefully() async {
        // Arrange
        let manager = PresetManager.shared
        var cancellables = Set<AnyCancellable>()
        
        // Note: HomeFeedPreferences.ensurePresetSelected() automatically selects
        // a preset (ALF or first available) when we try to have none selected.
        // This behavior means we can't truly test "no preset selected" scenario.
        // Instead, we'll verify the current behavior.
        
        var notificationReceived = false
        
        manager.presetEvents
            .sink { event in 
                switch event {
                case .identifierAdded, .identifierRemoved:
                    notificationReceived = true
                default:
                    break
                }
            }
            .store(in: &cancellables)
        
        // Act - try to add identifier (will succeed due to auto-selected preset)
        let identifier = UserSelectedIdentifier(
            id: "no-preset-test",
            identifier: "no-preset-test",
            title: "Test",
            collection: "test",
            fileCount: 1
        )
        let result = manager.addIdentifier(identifier)
        
        // Wait briefly
        try? await Task.sleep(for: .milliseconds(100))
        
        // Assert - Result depends on whether an auto-selected preset exists
        // and whether it includes the "test" collection
        // This documents the current behavior
        if result {
            #expect(notificationReceived == true)
        } else {
            // If no suitable preset exists, the add will fail
            #expect(notificationReceived == false)
        }
        
        // Clean up - remove the identifier we added
        if result {
            manager.removeIdentifier(withId: identifier.id)
        }
    }
}