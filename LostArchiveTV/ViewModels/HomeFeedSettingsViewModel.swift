import Foundation
import SwiftUI
import OSLog
import Combine

@MainActor
class HomeFeedSettingsViewModel: ObservableObject {
    @Published var useDefaultCollections: Bool = true
    @Published var collections: [CollectionItem] = []
    @Published var searchText: String = ""
    @Published var isLoading: Bool = false
    @Published var presets: [FeedPreset] = []
    @Published var showingNewPresetAlert: Bool = false
    @Published var newPresetName: String = ""
    @Published var showingEditPresetView: Bool = false
    @Published var selectedPresetForEdit: FeedPreset?
    
    private let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "HomeFeedSettings")
    private let databaseService: DatabaseService
    private let presetManager: PresetManager
    private var preferences: HomeFeedPreferences { presetManager.preferences }
    private var cancellables = Set<AnyCancellable>()
    
    struct CollectionItem: Identifiable, Equatable {
        let id: String
        let name: String
        var isEnabled: Bool
        let isPreferred: Bool
        var isExcluded: Bool
        
        static func == (lhs: CollectionItem, rhs: CollectionItem) -> Bool {
            return lhs.id == rhs.id
        }
    }
    
    init(databaseService: DatabaseService, presetManager: PresetManager = .shared) {
        self.databaseService = databaseService
        self.presetManager = presetManager
        loadSettings()
        subscribeToPresetChanges()
    }
    
    var filteredCollections: [CollectionItem] {
        if searchText.isEmpty {
            return collections
        } else {
            return collections.filter { $0.name.lowercased().contains(searchText.lowercased()) }
        }
    }
    
    var selectedPreset: FeedPreset? {
        return presets.first(where: { $0.isSelected })
    }
    
    // MARK: - Collection Loading and Management
    
    func loadCollections() async {
        isLoading = true
        do {
            let allCollections = try await databaseService.getAllCollections()
            let enabledCollectionIds = getEnabledCollectionIds()
            
            // Only default all collections to enabled if this is the first time loading
            // (i.e., no user preference has been saved yet)
            let hasUserMadeSelection = preferences.legacyEnabledCollections != nil
            let defaultToEnabled = !hasUserMadeSelection
            
            self.collections = allCollections.map { collection in
                CollectionItem(
                    id: collection.name,
                    name: collection.name,
                    isEnabled: defaultToEnabled || enabledCollectionIds.contains(collection.name),
                    isPreferred: collection.preferred,
                    isExcluded: collection.excluded
                )
            }
            
            // Sort collections alphabetically
            self.collections.sort { $0.name < $1.name }
            
        } catch {
            logger.error("Error loading collections: \(error.localizedDescription)")
        }
        isLoading = false
    }
    
    func toggleCollection(_ id: String) {
        if let index = collections.firstIndex(where: { $0.id == id }) {
            collections[index].isEnabled.toggle()
            saveSettings()
        }
    }
    
    func selectAll() {
        for index in collections.indices {
            collections[index].isEnabled = true
        }
        saveSettings()
    }
    
    func deselectAll() {
        for index in collections.indices {
            collections[index].isEnabled = false
        }
        saveSettings()
    }
    
    // MARK: - Settings Loading and Saving
    
    func loadSettings() {
        // Ensure migration happens first
        preferences.migrateToPresets()
        
        // If there's no saved preference, default to true
        useDefaultCollections = preferences.shouldUseDefaultCollections()
        if !preferences.hasSavedUseDefaultSetting {
            preferences.setUseDefaultCollections(true)
        }
        
        // Load presets
        presets = preferences.getAllPresets()
        
        // Load collections only once at init
        if collections.isEmpty {
            Task {
                await loadCollections()
                
                // After loading collections, sync them with the selected preset
                syncCollectionsWithSelectedPreset()
            }
        }
    }
    
    func saveSettings() {
        preferences.setUseDefaultCollections(useDefaultCollections)
        
        if let selectedPreset = selectedPreset {
            // If we have a selected preset, update its collections
            let enabledCollectionIds = collections
                .filter { $0.isEnabled }
                .map { $0.id }
            
            var updatedPreset = selectedPreset
            updatedPreset.enabledCollections = enabledCollectionIds
            preferences.updatePreset(updatedPreset)
        } else {
            // Legacy fallback if no preset is selected
            let enabledCollectionIds = collections
                .filter { $0.isEnabled }
                .map { $0.id }
            
            preferences.legacyEnabledCollections = enabledCollectionIds
        }
        
        // Reload presets
        presets = preferences.getAllPresets()
        
        // Automatically reload identifiers when settings change
        Task {
            await reloadIdentifiers()
        }
    }
    
    private func getEnabledCollectionIds() -> [String] {
        if let selectedPreset = selectedPreset {
            return selectedPreset.enabledCollections
        } else {
            return preferences.legacyEnabledCollections ?? []
        }
    }
    
    func toggleDefaultCollections() {
        useDefaultCollections.toggle()
        
        // First, explicitly save the UseDefaultCollections setting
        preferences.setUseDefaultCollections(useDefaultCollections)
        
        // Then save the rest of the settings
        saveSettings()
        
        // Log the change for debugging
        logger.debug("Toggled UseDefaultCollections to \(self.useDefaultCollections)")
    }
    
    // Reload identifiers - called when collection settings change
    func reloadIdentifiers() async {
        // Send collectionsUpdated event through PresetManager
        logger.debug("Reloading identifiers after settings change")
        
        if let selectedPreset = selectedPreset {
            let enabledCollectionIds = collections
                .filter { $0.isEnabled }
                .map { $0.id }
            
            presetManager.presetEvents.send(.collectionsUpdated(enabledCollectionIds, presetId: selectedPreset.id))
        }
    }
    
    /// The saved "Use Default" setting
    var savedUseDefaultCollections: Bool {
        return preferences.shouldUseDefaultCollections()
    }
    
    /// Saves the "Use Default" setting without touching the presets
    func saveUseDefaultCollections(_ useDefault: Bool) {
        preferences.setUseDefaultCollections(useDefault)
        useDefaultCollections = useDefault
    }
    
    // MARK: - Preset Management
    
    func loadPresets() {
        presets = preferences.getAllPresets()
    }
    
    @MainActor
    func syncCollectionsWithSelectedPreset() {
        guard let selectedPreset = selectedPreset else { return }
        
        for i in 0..<collections.count {
            collections[i].isEnabled = selectedPreset.enabledCollections.contains(collections[i].id)
        }
    }
    
    func selectPreset(withId id: String) {
        // Find the preset and use PresetManager to select it
        if let preset = presets.first(where: { $0.id == id }) {
            presetManager.setSelectedPreset(preset)
            
            // Set useDefaultCollections to false when selecting a preset
            useDefaultCollections = false
            preferences.setUseDefaultCollections(false)
            
            // The UI will update through the Combine subscription
        }
    }
    
    func createNewPreset(name: String) {
        // Get currently enabled collections
        let enabledCollectionIds = collections
            .filter { $0.isEnabled }
            .map { $0.id }
        
        // Get saved identifiers from the current preset
        let savedIdentifiers = presetManager.getIdentifiers()
        
        // Create a new preset
        let newPreset = FeedPreset(
            name: name,
            enabledCollections: enabledCollectionIds,
            savedIdentifiers: savedIdentifiers,
            isSelected: true // Automatically select the new preset
        )
        
        preferences.addPreset(newPreset)
        loadPresets()
        
        // Notify of changes
        saveSettings()
    }
    
    func updatePreset(_ preset: FeedPreset) {
        preferences.updatePreset(preset)
        loadPresets()
        
        // Update the collections view if this is the selected preset
        if preset.isSelected {
            syncCollectionsWithSelectedPreset()
        }
        
        // Notify of changes
        saveSettings()
    }
    
    func deletePreset(withId id: String) {
        preferences.deletePreset(withId: id)
        loadPresets()
        
        // If we now have a different selected preset, update the collections view
        syncCollectionsWithSelectedPreset()
        
        // Notify of changes
        saveSettings()
    }
    
    func getCurrentPresetName() -> String {
        return selectedPreset?.name ?? "Default"
    }
    
    // MARK: - Combine Subscriptions
    
    private func subscribeToPresetChanges() {
        // Subscribe to currentPreset changes from PresetManager
        presetManager.$currentPreset
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newPreset in
                guard let self = self else { return }
                
                // Update presets array to reflect the new selection
                self.presets = preferences.getAllPresets()
                
                // Sync collections with the new preset
                if newPreset != nil {
                    self.syncCollectionsWithSelectedPreset()
                }
                
                // Update useDefaultCollections state based on preset
                if newPreset != nil {
                    self.useDefaultCollections = false
                }
            }
            .store(in: &cancellables)
        
        // Subscribe to preset events for specific updates
        presetManager.presetEvents
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self = self else { return }
                
                switch event {
                case .presetChanged:
                    // Reload presets when a preset is changed
                    self.presets = preferences.getAllPresets()
                    self.syncCollectionsWithSelectedPreset()
                    
                case .collectionsUpdated(let collections, let presetId):
                    // If the update is for our selected preset, sync the UI
                    if let selectedPreset = self.selectedPreset, selectedPreset.id == presetId {
                        self.syncCollectionsWithSelectedPreset()
                    }
                    
                default:
                    break // Ignore identifier events in this view model
                }
            }
            .store(in: &cancellables)
    }
}