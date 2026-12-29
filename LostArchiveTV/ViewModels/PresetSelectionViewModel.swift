import Foundation
import SwiftUI
import Combine

@MainActor
class PresetSelectionViewModel: ObservableObject {
    @Published var presets: [FeedPreset] = []
    
    private let presetManager: PresetManager
    private var changes: AnyCancellable?
    
    init(presetManager: PresetManager? = nil) {
        self.presetManager = presetManager ?? .shared
        loadPresets()
        changes = self.presetManager.presetEvents
            .filter { $0 == .presetsReplaced }
            .sink { [weak self] _ in self?.loadPresets() }
    }
    
    func loadPresets() {
        presets = presetManager.preferences.getAllPresets()
    }
    
    /// - Returns: Nil when the preset is gone. The list then shows those that are left.
    func saveIdentifierToPreset(preset: FeedPreset, identifier: String, title: String, collection: String, fileCount: Int) -> (title: String, presetName: String, isDuplicate: Bool)? {
        // Create the new saved identifier
        let newSavedIdentifier = UserSelectedIdentifier(
            id: identifier,
            identifier: identifier,
            title: title,
            collection: collection,
            fileCount: fileCount
        )
        
        // Check if the identifier is already in the preset
        guard let preset = presetManager.preferences.getAllPresets().first(where: { $0.id == preset.id }) else {
            loadPresets()
            return nil
        }
        let alreadyExists = preset.savedIdentifiers.contains(where: { $0.identifier == identifier })
        
        if !alreadyExists {
            // Add to the preset via the PresetManager
            presetManager.addIdentifier(newSavedIdentifier, toPresetWithId: preset.id)
            
            return (title: title, presetName: preset.name, isDuplicate: false)
        } else {
            return (title: title, presetName: preset.name, isDuplicate: true)
        }
    }
    
    func createNewPresetAndSaveIdentifier(name: String, identifier: String, title: String, collection: String, fileCount: Int) -> (title: String, presetName: String) {
        // Get enabled collections from current settings
        let enabledCollectionIds = presetManager.preferences.getEnabledCollections() ?? []
        
        // Create identifier
        let newSavedIdentifier = UserSelectedIdentifier(
            id: identifier,
            identifier: identifier,
            title: title,
            collection: collection,
            fileCount: fileCount
        )
        
        // Create new preset
        let newPreset = FeedPreset(
            name: name,
            enabledCollections: enabledCollectionIds,
            savedIdentifiers: [newSavedIdentifier],
            isSelected: false // Don't auto-select the new preset
        )
        
        presetManager.preferences.addPreset(newPreset)
        loadPresets()
        
        return (title: title, presetName: name)
    }
}