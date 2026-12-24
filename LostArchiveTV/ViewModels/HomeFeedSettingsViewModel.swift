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
            let enabledCollectionIds = savedCollectionIds
            
            self.collections = allCollections.map { collection in
                CollectionItem(
                    id: collection.name,
                    name: collection.name,
                    // Everything the app may show is on until the user has made a choice
                    isEnabled: enabledCollectionIds?.contains(collection.name) ?? !collection.excluded,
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
            saveCollections()
        }
    }
    
    /// Turns on every collection, except those the app excludes: these stay as the user left them.
    func selectAll() {
        for index in collections.indices where !collections[index].isExcluded {
            collections[index].isEnabled = true
        }
        saveCollections()
    }
    
    func deselectAll() {
        for index in collections.indices {
            collections[index].isEnabled = false
        }
        saveCollections()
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
            }
        }
    }
    
    /// Saves which collections are on. Call this only when the user changed them.
    private func saveCollections() {
        // The list loads in the background. While it is empty it says nothing about the user's choice.
        guard !collections.isEmpty else {
            logger.error("Collections are not loaded, so the selection was not saved")
            return
        }
        
        // Keep what the list can't show, such as collections missing from this version's database
        let listed = Set(collections.map(\.id))
        let unlisted = (savedCollectionIds ?? []).filter { !listed.contains($0) }
        let enabledCollectionIds = collections.filter(\.isEnabled).map(\.id) + unlisted
        
        // Read the preset again: its identifiers may have changed elsewhere
        if var preset = preferences.getSelectedPreset() {
            preset.enabledCollections = enabledCollectionIds
            preferences.updatePreset(preset)
        } else {
            preferences.legacyEnabledCollections = enabledCollectionIds
        }
        
        presetsDidChange()
    }
    
    /// Shows the saved presets and tells the feed about them
    private func presetsDidChange() {
        loadPresets()
        syncCollectionsWithSelectedPreset()
        
        Task {
            await reloadIdentifiers()
        }
    }
    
    /// The saved choice of collections, or nil if the user never made one
    private var savedCollectionIds: [String]? {
        return preferences.getSelectedPreset()?.enabledCollections ?? preferences.legacyEnabledCollections
    }
    
    // Reload identifiers - called when collection settings change
    func reloadIdentifiers() async {
        // Send collectionsUpdated event through PresetManager
        logger.debug("Reloading identifiers after settings change")
        
        if let selectedPreset = selectedPreset {
            presetManager.presetEvents.send(.collectionsUpdated(selectedPreset.enabledCollections, presetId: selectedPreset.id))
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
        // Get saved identifiers from the current preset
        let savedIdentifiers = presetManager.getIdentifiers()
        
        // Create a new preset with the current collections
        let newPreset = FeedPreset(
            name: name,
            enabledCollections: savedCollectionIds ?? collections.filter(\.isEnabled).map(\.id),
            savedIdentifiers: savedIdentifiers,
            isSelected: true // Automatically select the new preset
        )
        
        preferences.addPreset(newPreset)
        presetsDidChange()
    }
    
    func updatePreset(_ preset: FeedPreset) {
        preferences.updatePreset(preset)
        presetsDidChange()
    }
    
    func deletePreset(withId id: String) {
        preferences.deletePreset(withId: id)
        presetsDidChange()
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