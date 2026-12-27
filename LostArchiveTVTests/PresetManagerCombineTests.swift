import Testing
import Foundation
@testable import LATV

@MainActor
struct PresetManagerCombineTests {
    
    // MARK: - Current Preset
    
    @Test
    func addIdentifierToCurrentPreset_updatesCountImmediately() throws {
        let harness = try PresetHarness(presets: [.test("P", selected: true)])
        
        #expect(harness.manager.addIdentifier(.test("A")))
        
        #expect(harness.manager.identifiers.map(\.id) == ["A"])
        #expect(harness.identifierCounts == [0, 1])
        #expect(harness.savedPreset("P")?.savedIdentifiers.map(\.id) == ["A"])
    }
    
    @Test
    func addIdentifierToCurrentPreset_sendsCorrectEvent() throws {
        let harness = try PresetHarness(presets: [.test("P", selected: true)])
        
        harness.manager.addIdentifier(.test("A"))
        
        #expect(harness.events == [.identifierAdded(.test("A"), presetId: "P")])
    }
    
    @Test
    func removeIdentifierFromCurrentPreset_updatesCountImmediately() throws {
        let harness = try PresetHarness(presets: [.test("P", identifiers: [.test("A")], selected: true)])
        
        #expect(harness.manager.removeIdentifier(withId: "A"))
        
        #expect(harness.manager.identifiers.isEmpty)
        #expect(harness.identifierCounts == [1, 0])
        #expect(harness.savedPreset("P")?.savedIdentifiers.isEmpty == true)
    }
    
    @Test
    func removeIdentifierFromCurrentPreset_sendsCorrectEvent() throws {
        let harness = try PresetHarness(presets: [.test("P", identifiers: [.test("A")], selected: true)])
        
        harness.manager.removeIdentifier(withId: "A")
        
        #expect(harness.events == [.identifierRemoved(id: "A", presetId: "P")])
    }
    
    // MARK: - Other Presets
    
    @Test
    func addIdentifierToOtherPreset_doesNotUpdateCurrentIdentifiers() throws {
        let harness = try PresetHarness(presets: [.test("Current", selected: true), .test("Other")])
        
        #expect(harness.manager.addIdentifier(.test("A"), toPresetWithId: "Other"))
        
        #expect(harness.manager.identifiers.isEmpty)
        #expect(harness.identifierCounts == [0])
        #expect(harness.manager.getIdentifiers(fromPresetWithId: "Other").map(\.id) == ["A"])
        #expect(harness.savedPreset("Other")?.savedIdentifiers.map(\.id) == ["A"])
    }
    
    @Test
    func addIdentifierToOtherPreset_stillSendsEvent() throws {
        let harness = try PresetHarness(presets: [.test("Current", selected: true), .test("Other")])
        
        harness.manager.addIdentifier(.test("A"), toPresetWithId: "Other")
        
        #expect(harness.events == [.identifierAdded(.test("A"), presetId: "Other")])
    }
    
    @Test
    func removeIdentifierFromOtherPreset_doesNotUpdateCurrentIdentifiers() throws {
        let harness = try PresetHarness(presets: [
            .test("Current", identifiers: [.test("mine")], selected: true),
            .test("Other", identifiers: [.test("theirs")])
        ])
        
        #expect(harness.manager.removeIdentifier(withId: "theirs", fromPresetWithId: "Other"))
        
        #expect(harness.manager.identifiers.map(\.id) == ["mine"])
        #expect(harness.identifierCounts == [1])
        #expect(harness.savedPreset("Other")?.savedIdentifiers.isEmpty == true)
    }
    
    // MARK: - Many Operations
    
    @Test
    func rapidAddRemoveOperations_maintainsAccurateCounts() throws {
        let harness = try PresetHarness(presets: [.test("P", selected: true)])
        
        for index in 1...5 {
            #expect(harness.manager.addIdentifier(.test("\(index)")))
        }
        #expect(harness.manager.removeIdentifier(withId: "2"))
        #expect(harness.manager.removeIdentifier(withId: "4"))
        #expect(harness.manager.addIdentifier(.test("extra")))
        
        #expect(harness.manager.identifiers.map(\.id) == ["1", "3", "5", "extra"])
        #expect(harness.identifierCounts == [0, 1, 2, 3, 4, 5, 4, 3, 4])
        #expect(harness.events.count == 8)
    }
    
    @Test
    func concurrentAddRemoveOperations_maintainsConsistency() async throws {
        let harness = try PresetHarness(presets: [.test("P", selected: true)])
        let manager = harness.manager
        
        await withTaskGroup(of: Void.self) { group in
            for index in 1...10 {
                group.addTask { await _ = manager.addIdentifier(.test("\(index)")) }
            }
            await group.waitForAll()
            
            for index in [2, 4, 6, 8] {
                group.addTask { await _ = manager.removeIdentifier(withId: "\(index)") }
            }
        }
        
        #expect(Set(manager.identifiers.map(\.id)) == ["1", "3", "5", "7", "9", "10"])
        #expect(harness.savedPreset("P")?.savedIdentifiers.count == 6)
        #expect(harness.events.count == 14)
    }
}
