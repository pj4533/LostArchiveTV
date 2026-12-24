import Foundation
import OSLog

// Stores the home feed settings and presets.
// Separate from HomeFeedSettingsViewModel to avoid async/await compilation issues
class HomeFeedPreferences {
    static let shared = HomeFeedPreferences(defaults: .app)
    
    private let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "HomeFeedPreferences")
    
    // Storage keys. These and the stored formats are shared with released versions: do not change them.
    static let presetsKey = "FeedPresets"
    static let useDefaultKey = "UseDefaultCollections"
    static let enabledCollectionsKey = "EnabledCollections"
    static let legacyIdentifiersKey = "UserSelectedIdentifiers"
    static let hasAddedALFPresetKey = "HasAddedALFPreset"
    
    private let defaults: UserDefaults
    private var presets: [FeedPreset] = []
    
    init(defaults: UserDefaults) {
        self.defaults = defaults
        loadPresets()
        migrateToPresetsIfNeeded()
    }
    
    // Check if user has custom collection settings
    func getEnabledCollections() -> [String]? {
        if shouldUseDefaultCollections() {
            return nil
        }
        
        // Use the selected preset, or fall back to the settings from before presets existed
        return getSelectedPreset()?.enabledCollections ?? legacyEnabledCollections
    }
    
    // Check if we should use default collections. Defaults to true if the setting isn't saved yet.
    func shouldUseDefaultCollections() -> Bool {
        return !hasSavedUseDefaultSetting || defaults.bool(forKey: Self.useDefaultKey)
    }
    
    func setUseDefaultCollections(_ useDefault: Bool) {
        defaults.set(useDefault, forKey: Self.useDefaultKey)
    }
    
    var hasSavedUseDefaultSetting: Bool {
        return defaults.object(forKey: Self.useDefaultKey) != nil
    }
    
    // Collections chosen before presets existed, or while no preset is selected
    var legacyEnabledCollections: [String]? {
        get { defaults.stringArray(forKey: Self.enabledCollectionsKey) }
        set { defaults.set(newValue, forKey: Self.enabledCollectionsKey) }
    }
    
    // MARK: - Presets Management
    
    // Load all presets from UserDefaults
    private func loadPresets() {
        guard let data = defaults.data(forKey: Self.presetsKey) else {
            presets = []
            return
        }
        
        do {
            presets = try JSONDecoder().decode([FeedPreset].self, from: data)
            
            // Ensure there's always at least one selected preset
            ensurePresetSelected()
        } catch {
            logger.error("Failed to decode presets: \(error.localizedDescription)")
            presets = []
        }
    }
    
    // Ensures that at least one preset is selected, defaulting to ALF or the first preset
    private func ensurePresetSelected() {
        // Skip if we have no presets yet
        if presets.isEmpty {
            return
        }
        
        // Check if we already have a selected preset
        if presets.contains(where: { $0.isSelected }) {
            return
        }
        
        // Try to find the ALF preset first
        if let alfIndex = presets.firstIndex(where: { $0.name == "ALF" }) {
            presets[alfIndex].isSelected = true
            logger.debug("Selected ALF preset by default")
        } else if !presets.isEmpty {
            // Otherwise select the first preset
            presets[0].isSelected = true
            logger.debug("Selected first preset by default: \(self.presets[0].name)")
        }
        
        // Save the updated selection
        savePresets()
    }
    
    // Save all presets to UserDefaults
    private func savePresets() {
        do {
            let data = try JSONEncoder().encode(presets)
            defaults.set(data, forKey: Self.presetsKey)
        } catch {
            logger.error("Failed to encode presets: \(error.localizedDescription)")
        }
    }
    
    // Get all presets
    func getAllPresets() -> [FeedPreset] {
        return presets
    }
    
    // Get the currently selected preset
    func getSelectedPreset() -> FeedPreset? {
        return presets.first(where: { $0.isSelected })
    }
    
    // Select a preset
    func selectPreset(withId id: String) {
        for i in 0..<presets.count {
            presets[i].isSelected = presets[i].id == id
        }
        savePresets()
    }
    
    // Add a new preset
    func addPreset(_ preset: FeedPreset) {
        // Deselect other presets if this one is selected
        if preset.isSelected {
            for i in 0..<presets.count {
                presets[i].isSelected = false
            }
        }
        presets.append(preset)
        
        // Ensure there's always a selected preset
        ensurePresetSelected()
        
        savePresets()
    }
    
    // Update an existing preset
    func updatePreset(_ preset: FeedPreset) {
        guard let index = presets.firstIndex(where: { $0.id == preset.id }) else {
            return
        }
        
        // If this preset is becoming selected, deselect others
        if preset.isSelected && !presets[index].isSelected {
            for i in 0..<presets.count {
                if i != index {
                    presets[i].isSelected = false
                }
            }
        }
        
        presets[index] = preset
        savePresets()
    }
    
    // Delete a preset
    func deletePreset(withId id: String) {
        presets.removeAll(where: { $0.id == id })
        
        // If the selected preset was deleted, select another one
        ensurePresetSelected()
        
        savePresets()
    }
    
    // Create initial preset from legacy settings if needed
    private func migrateToPresetsIfNeeded() {
        // Skip if we already have presets
        if !presets.isEmpty {
            return
        }
        
        // Skip if using default collections
        if shouldUseDefaultCollections() {
            return
        }
        
        // Get legacy enabled collections
        let legacyCollections = legacyEnabledCollections ?? []
        
        // Get saved identifiers from UserDefaults directly
        var savedIdentifiers: [UserSelectedIdentifier] = []
        if let data = defaults.data(forKey: Self.legacyIdentifiersKey) {
            do {
                savedIdentifiers = try JSONDecoder().decode([UserSelectedIdentifier].self, from: data)
            } catch {
                logger.error("Failed to decode legacy user-selected identifiers during migration: \(error.localizedDescription)")
            }
        }
        
        // Create a preset from legacy settings
        let currentPreset = FeedPreset(
            name: "Current",
            enabledCollections: legacyCollections,
            savedIdentifiers: savedIdentifiers,
            isSelected: true
        )
        
        presets = [currentPreset]
        savePresets()
        
        logger.debug("Migrated legacy settings to 'Current' preset")
    }
    
    // Call this before showing the presets
    func migrateToPresets() {
        // Add the ALF preset if it doesn't already exist
        addALFPresetIfNeeded()
    }
    
    // Adds ALF preset if it hasn't been added before
    private func addALFPresetIfNeeded() {
        // If we've already added the ALF preset, do nothing
        if defaults.bool(forKey: Self.hasAddedALFPresetKey) {
            return
        }
        
        // Create the ALF preset with the specific identifier
        let alfIdentifier = UserSelectedIdentifier(
            id: "ALF-The-Complete-Series",
            identifier: "ALF-The-Complete-Series",
            title: "ALF - The Complete Series",
            collection: "avgeeks",
            fileCount: 1
        )
        
        // Create the preset - select it if no other preset is selected
        let shouldSelect = !presets.contains(where: { $0.isSelected })
        let alfPreset = FeedPreset(
            name: "ALF",
            enabledCollections: [],
            savedIdentifiers: [alfIdentifier],
            isSelected: shouldSelect
        )
        
        // Add the preset to our list
        addPreset(alfPreset)
        
        // Mark that we've added the ALF preset
        defaults.set(true, forKey: Self.hasAddedALFPresetKey)
        
        logger.debug("Added ALF preset to user's presets")
    }
}
