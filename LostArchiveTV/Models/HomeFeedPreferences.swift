import Foundation
import OSLog

// Stores the home feed settings and presets.
// Separate from HomeFeedSettingsViewModel to avoid async/await compilation issues
//
// The settings screen changes the presets on the main thread, while the home feed picks videos from them in the background.
// So everything that touches `presets` holds the lock.
final class HomeFeedPreferences: @unchecked Sendable {
    static let shared = HomeFeedPreferences(defaults: .app)
    
    private let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "HomeFeedPreferences")
    
    // Storage keys. These and the stored formats are shared with released versions: do not change them.
    static let presetsKey = "FeedPresets"
    static let useDefaultKey = "UseDefaultCollections"
    static let enabledCollectionsKey = "EnabledCollections"
    static let legacyIdentifiersKey = "UserSelectedIdentifiers"
    static let hasAddedALFPresetKey = "HasAddedALFPreset"
    static let hasMigratedLegacyIdentifiersKey = "HasMigratedLegacyIdentifiers"
    
    private let defaults: UserDefaults
    // Recursive, because saving tells observers right away, and they may read the presets
    private let lock = NSRecursiveLock()
    private var presets: [FeedPreset] = []
    
    /// Called on the main thread after the user has changed something that is synced
    var onUserChange: (@MainActor () -> Void)?
    /// Called with what the user has removed, after that was saved. Nothing else may be reported here:
    /// it is then removed from the user's other devices too.
    var onUserRemoval: (@MainActor ([SyncRemoval]) -> Void)?
    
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
        presets = SavedList.load(FeedPreset.self, forKey: Self.presetsKey, from: defaults)
        
        // Ensure there's always at least one selected preset
        ensurePresetSelected()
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
    @discardableResult
    private func savePresets() -> Bool {
        do {
            let data = try JSONEncoder().encode(presets)
            defaults.set(data, forKey: Self.presetsKey)
            return true
        } catch {
            logger.error("Failed to encode presets: \(error.localizedDescription)")
            return false
        }
    }
    
    /// Tells sync what the user did. Not while the lock is held.
    private func report(removing removals: [SyncRemoval] = []) {
        let tell: @MainActor () -> Void = { [weak self] in
            if !removals.isEmpty { self?.onUserRemoval?(removals) }
            self?.onUserChange?()
        }
        if Thread.isMainThread {
            // At once: a removal that is not noted comes back
            MainActor.assumeIsolated(tell)
        } else {
            Task { @MainActor in tell() }
        }
    }
    
    // Get all presets
    func getAllPresets() -> [FeedPreset] {
        lock.lock()
        defer { lock.unlock() }
        return presets
    }
    
    // Get the currently selected preset
    func getSelectedPreset() -> FeedPreset? {
        lock.lock()
        defer { lock.unlock() }
        return presets.first(where: { $0.isSelected })
    }
    
    // Select a preset. One that is gone changes nothing.
    func selectPreset(withId id: String) {
        lock.lock()
        defer { lock.unlock() }
        guard presets.contains(where: { $0.id == id }) else { return }
        for i in 0..<presets.count {
            presets[i].isSelected = presets[i].id == id
        }
        savePresets()
    }
    
    // Add a new preset
    func addPreset(_ preset: FeedPreset) {
        insertPreset(preset)
        report()
    }
    
    // Presets that the app makes by itself come in here: they are no change by the user
    private func insertPreset(_ preset: FeedPreset) {
        lock.lock()
        defer { lock.unlock() }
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
    
    // MARK: - Editing a Preset
    
    // Each of these changes only what it names, in the preset as it is now. A screen can be older than the preset:
    // saving the whole preset from there would undo what another window or device has changed.
    
    /// Changes one preset and saves it, all under the lock.
    /// - Returns: False when the preset is gone, or when `change` says that there is nothing to do
    private func edit(_ id: String, _ change: (inout FeedPreset) -> Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let index = presets.firstIndex(where: { $0.id == id }) else {
            logger.error("Cannot change a preset that is gone")
            return false
        }
        guard change(&presets[index]) else { return false }
        return savePresets()
    }
    
    /// - Returns: False when the preset is gone or already has the video
    @MainActor @discardableResult
    func addVideo(_ video: UserSelectedIdentifier, toPreset id: String) -> Bool {
        let isAdded = edit(id) { preset in
            guard !preset.savedIdentifiers.contains(where: { $0.identifier == video.identifier }) else { return false }
            preset.savedIdentifiers.append(video)
            return true
        }
        if isAdded { report() }
        return isAdded
    }
    
    @MainActor @discardableResult
    func removeVideo(_ identifier: String, fromPreset id: String) -> Bool {
        let isRemoved = edit(id) { preset in
            let count = preset.savedIdentifiers.count
            preset.savedIdentifiers.removeAll { $0.identifier == identifier }
            return preset.savedIdentifiers.count < count
        }
        if isRemoved { report(removing: [.video(identifier, preset: id)]) }
        return isRemoved
    }
    
    @MainActor @discardableResult
    func setCollection(_ name: String, enabled: Bool, inPreset id: String) -> Bool {
        setCollections(on: enabled ? [name] : [], off: enabled ? [] : [name], inPreset: id)
    }
    
    /// Collections that are in neither list stay as they are.
    @MainActor @discardableResult
    func setCollections(on: [String], off: [String], inPreset id: String) -> Bool {
        let off = Set(off)
        var removed: [String] = []
        let isChanged = edit(id) { preset in
            let present = Set(preset.enabledCollections)
            let added = on.filter { !present.contains($0) }
            removed = present.intersection(off).sorted()
            guard !added.isEmpty || !removed.isEmpty else { return false }
            preset.enabledCollections = preset.enabledCollections.filter { !off.contains($0) } + added
            return true
        }
        if isChanged { report(removing: removed.map { .collection($0, preset: id) }) }
        return isChanged
    }
    
    @MainActor @discardableResult
    func renamePreset(withId id: String, to name: String) -> Bool {
        let isRenamed = edit(id) { preset in
            guard preset.name != name else { return false }
            preset.name = name
            return true
        }
        if isRenamed { report() }
        return isRenamed
    }
    
    // Delete a preset
    func deletePreset(withId id: String) {
        lock.lock()
        let count = presets.count
        presets.removeAll(where: { $0.id == id })
        let isDeleted = presets.count < count
        
        // If the selected preset was deleted, select another one
        ensurePresetSelected()
        
        savePresets()
        lock.unlock()
        if isDeleted { report(removing: [.preset(id)]) }
    }
    
    // MARK: - Sync
    
    /// The bytes as they are stored, with whatever is damaged in them
    var storedPresets: Data? { defaults.data(forKey: Self.presetsKey) }
    
    /// Puts other presets in the place of all present ones. Saves nothing when they are the same, and reports nothing.
    /// - Returns: False when they could not be saved. Nothing is changed then.
    func replacePresets(_ new: [FeedPreset]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let old = presets
        guard !SyncLists(presets: new, favorites: []).samePresetsStored(as: SyncLists(presets: old, favorites: [])) else { return true }
        presets = new
        ensurePresetSelected()
        guard savePresets() else {
            presets = old
            return false
        }
        return true
    }
    
    /// Puts back bytes from a copy, exactly as they were
    func replaceStoredData(_ data: Data?) {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(data, forKey: Self.presetsKey)
        loadPresets()
    }
    
    /// The user had the ALF preset and has deleted it
    var alfWasDeleted: Bool {
        defaults.bool(forKey: Self.hasAddedALFPresetKey) && !getAllPresets().contains(where: SyncSeed.isALF)
    }
    
    /// It was added on some device, so it is not added here again
    func noteALFPresetIsKnown() {
        guard !defaults.bool(forKey: Self.hasAddedALFPresetKey) else { return }
        defaults.set(true, forKey: Self.hasAddedALFPresetKey)
    }
    
    // MARK: - Migration
    
    // Turn what was saved before presets existed into a preset
    private func migrateToPresetsIfNeeded() {
        let hasMigratedIdentifiers = defaults.bool(forKey: Self.hasMigratedLegacyIdentifiersKey)
        // Set last, so that nothing is lost if the app is interrupted before the preset is saved
        defer { defaults.set(true, forKey: Self.hasMigratedLegacyIdentifiersKey) }
        
        let identifiers = hasMigratedIdentifiers
            ? []
            : SavedList.load(UserSelectedIdentifier.self, forKey: Self.legacyIdentifiersKey, from: defaults)
        
        if presets.isEmpty && !shouldUseDefaultCollections() {
            // The custom feed needs a preset, even an empty one. After the last preset was deleted, every device that syncs
            // makes this one, so it has to be the same on all of them.
            insertPreset(FeedPreset(
                id: hasMigratedIdentifiers ? SyncSeed.currentID : UUID().uuidString,
                name: Self.migratedPresetName,
                enabledCollections: legacyEnabledCollections ?? [],
                savedIdentifiers: identifiers,
                isSelected: true
            ))
            logger.debug("Migrated legacy settings to a preset")
        } else if !identifiers.isEmpty && !wereMigratedBefore(identifiers) {
            // Versions up to 1.1 left these behind when the default feed was on. Not selected, so that
            // the feed stays the same (without any other preset it does become the selected one).
            insertPreset(FeedPreset(
                name: "Saved Videos",
                enabledCollections: legacyEnabledCollections ?? [],
                savedIdentifiers: identifiers
            ))
            logger.debug("Migrated \(identifiers.count) legacy identifiers to a preset")
        }
    }
    
    private static let migratedPresetName = "Current"
    
    // Versions up to 1.1 did not record that they had migrated. The preset they made was always the first one,
    // because the ALF preset is only added later. It may have been renamed or changed since.
    private func wereMigratedBefore(_ identifiers: [UserSelectedIdentifier]) -> Bool {
        guard let first = presets.first else { return false }
        if first.name == Self.migratedPresetName { return true }
        
        let legacy = Set(identifiers.map(\.identifier))
        return first.name != "ALF" && first.savedIdentifiers.contains { legacy.contains($0.identifier) }
    }
    
    // Call this before showing the presets
    func migrateToPresets() {
        // Add the ALF preset if it doesn't already exist
        addALFPresetIfNeeded()
    }
    
    // Adds ALF preset if it hasn't been added before
    private func addALFPresetIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        // If we've already added the ALF preset, do nothing
        if defaults.bool(forKey: Self.hasAddedALFPresetKey) {
            return
        }
        // It has come from another device
        if presets.contains(where: { $0.id == SyncSeed.alfID }) {
            noteALFPresetIsKnown()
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
            id: SyncSeed.alfID,
            name: "ALF",
            enabledCollections: [],
            savedIdentifiers: [alfIdentifier],
            isSelected: shouldSelect
        )
        
        // Add the preset to our list
        insertPreset(alfPreset)
        
        // Mark that we've added the ALF preset
        defaults.set(true, forKey: Self.hasAddedALFPresetKey)
        
        logger.debug("Added ALF preset to user's presets")
    }
}
