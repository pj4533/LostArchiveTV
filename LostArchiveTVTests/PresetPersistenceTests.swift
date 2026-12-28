import Testing
import Foundation
import os
@testable import LATV

/// Issue #138: saved presets must survive when some or all of them can't be read.
struct PresetPersistenceTests {
    private let storage: TestDefaults
    private let key = HomeFeedPreferences.presetsKey
    
    private static let identifierA = #"{"id":"A","identifier":"A","title":"T","collection":"c","fileCount":1}"#
    
    init() throws {
        storage = try TestDefaults()
    }
    
    private func preset(_ id: String, identifiers: String = "", selected: Bool = false) -> String {
        #"{"id":"\#(id)","name":"\#(id)","enabledCollections":["c"],"savedIdentifiers":[\#(identifiers)],"isSelected":\#(selected)}"#
    }
    
    /// In custom mode the launch itself used to replace the stored presets.
    @Test(arguments: [#"[{"id":1}]"#, #"{"version":2}"#, #"[{"id":"cut"#])
    func undecodablePresets_surviveLaunchInCustomMode(stored: String) {
        let original = Data(stored.utf8)
        storage.defaults.set(original, forKey: key)
        storage.defaults.set(false, forKey: HomeFeedPreferences.useDefaultKey)
        
        let preferences = HomeFeedPreferences(defaults: storage.defaults)
        
        #expect(storage.copies(of: original) == 1)
        #expect(preferences.getSelectedPreset()?.name == "Current") // still a usable feed
    }
    
    @Test(arguments: [#"[{"id":1}]"#, #"{"version":2}"#, #"[{"id":"cut"#])
    func undecodablePresets_surviveTheNextSaveInDefaultMode(stored: String) {
        let original = Data(stored.utf8)
        storage.defaults.set(original, forKey: key)
        
        HomeFeedPreferences(defaults: storage.defaults).migrateToPresets() // opening Settings adds the ALF preset
        
        #expect(storage.copies(of: original) == 1)
        #expect(HomeFeedPreferences(defaults: storage.defaults).getAllPresets().map(\.name) == ["ALF"])
    }
    
    @Test
    func readablePresets_areKeptWhenOneIsBad() {
        // Arrange
        let original = Data("[\(preset("P1")),{\"id\":1},\(preset("P2", identifiers: Self.identifierA, selected: true))]".utf8)
        storage.defaults.set(original, forKey: key)
        storage.defaults.set(false, forKey: HomeFeedPreferences.useDefaultKey)
        
        // Act
        let preferences = HomeFeedPreferences(defaults: storage.defaults)
        preferences.addPreset(.test("New"))
        
        // Assert
        let reloaded = HomeFeedPreferences(defaults: storage.defaults)
        #expect(reloaded.getAllPresets().map(\.id) == ["P1", "P2", "New"])
        #expect(reloaded.getSelectedPreset()?.id == "P2")
        #expect(reloaded.getSelectedPreset()?.savedIdentifiers.map(\.id) == ["A"])
        #expect(storage.copies(of: original) == 1)
    }
    
    @Test
    func presetWithOneBadIdentifier_keepsTheOthers() {
        let original = Data("[\(preset("P", identifiers: "{\"id\":\"no title\"},\(Self.identifierA)", selected: true))]".utf8)
        storage.defaults.set(original, forKey: key)
        
        let preferences = HomeFeedPreferences(defaults: storage.defaults)
        preferences.addPreset(.test("New"))
        
        #expect(preferences.getAllPresets().map(\.id) == ["P", "New"])
        #expect(preferences.getSelectedPreset()?.savedIdentifiers.map(\.id) == ["A"])
        #expect(storage.copies(of: original) == 1)
    }
    
    /// These are read once, when presets are first created, so skipped ones would never come back.
    @Test
    func legacyIdentifiers_areMigratedEvenIfOneIsBad() {
        storage.defaults.set(Data("[{\"id\":1},\(Self.identifierA)]".utf8), forKey: HomeFeedPreferences.legacyIdentifiersKey)
        storage.defaults.set(false, forKey: HomeFeedPreferences.useDefaultKey)
        
        let preferences = HomeFeedPreferences(defaults: storage.defaults)
        
        #expect(preferences.getSelectedPreset()?.savedIdentifiers.map(\.id) == ["A"])
    }

    /// Settings changes the presets on the main thread, while the home feed picks its videos in the background.
    @Test
    func presets_canBeReadWhileSettingsChangesThem() async {
        let preferences = HomeFeedPreferences(defaults: storage.defaults)
        let videos = (0..<50).map { UserSelectedIdentifier(id: "v\($0)", identifier: "v\($0)", title: "", collection: "avgeeks", fileCount: 1) }
        // Many, because selecting one goes through all of them
        for name in (0..<60).map({ "\($0)" }) + ["A", "B"] {
            preferences.addPreset(FeedPreset(id: name, name: name, enabledCollections: [name], savedIdentifiers: videos, isSelected: true))
        }
        let isDone = OSAllocatedUnfairLock(initialState: false), started = OSAllocatedUnfairLock(initialState: 0)
        let readers = (0..<3).map { _ in
            Task.detached {
                var wrong = 0, reads = 0
                started.withLock { $0 += 1 }
                while !isDone.withLock({ $0 }) {
                    let selected = preferences.getAllPresets().filter(\.isSelected)
                    if selected.count != 1 || preferences.getSelectedPreset()?.savedIdentifiers.count != 50 { wrong += 1 }
                    reads += 1
                }
                return (wrong: wrong, reads: reads)
            }
        }
        // The threads can all be busy with other tests
        #expect(await eventually { started.withLock { $0 } == 3 })
        for step in 0..<300 {
            preferences.selectPreset(withId: step.isMultiple(of: 2) ? "A" : "B")
            preferences.addPreset(FeedPreset(id: "C", name: "C", enabledCollections: [], savedIdentifiers: videos, isSelected: true))
            preferences.deletePreset(withId: "C")
        }
        isDone.withLock { $0 = true }
        for reader in readers {
            let result = await reader.value
            #expect(result.wrong == 0)
            #expect(result.reads > 0)
        }
    }
}
