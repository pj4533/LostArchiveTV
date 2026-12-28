//
//  PresetManager.swift
//  LostArchiveTV
//
//  Created by Claude on 5/14/25.
//

import Foundation
import OSLog
import SwiftUI
import Combine

enum PresetEvent: Equatable {
    case identifierAdded(UserSelectedIdentifier, presetId: String)
    case identifierRemoved(id: String, presetId: String)
    case presetChanged(FeedPreset)
    case collectionsUpdated([String], presetId: String)
    /// Any preset may be another one now, or gone: they came from iCloud or from a copy
    case presetsReplaced
}

/// Manager for presets and their identifiers, providing a single interface for all preset operations
@MainActor
class PresetManager: ObservableObject {
    static let shared = PresetManager(preferences: .shared)
    
    let preferences: HomeFeedPreferences
    
    private let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "PresetManager")
    
    @Published private(set) var currentPreset: FeedPreset?
    @Published private(set) var identifiers: [UserSelectedIdentifier] = []
    let presetEvents = PassthroughSubject<PresetEvent, Never>()
    
    init(preferences: HomeFeedPreferences) {
        self.preferences = preferences
        // Initialize current preset from selected preset
        self.currentPreset = preferences.getSelectedPreset()
        // Load identifiers for current preset
        self.identifiers = loadIdentifiers()
    }
    
    private func loadIdentifiers() -> [UserSelectedIdentifier] {
        guard let preset = currentPreset else {
            return []
        }
        return preset.savedIdentifiers
    }
    
    // MARK: - Preset Selection
    
    /// Sets the selected preset and updates all related state
    /// - Parameter preset: The preset to select
    func setSelectedPreset(_ preset: FeedPreset) {
        // Store the preset in UserDefaults
        preferences.selectPreset(withId: preset.id)
        
        // Update currentPreset. The one that was passed can be older than the saved one, or gone.
        guard let selected = preferences.getSelectedPreset(), selected.id == preset.id else { return }
        currentPreset = selected
        
        // Send presetChanged event
        presetEvents.send(.presetChanged(preset))
        
        // Update identifiers array
        identifiers = loadIdentifiers()
    }
    
    /// Reads the presets again after they were replaced from outside
    func reload() {
        let selected = preferences.getSelectedPreset()
        // The id says nothing about the content
        if selected.map(SyncLists.PresetContent.init) != currentPreset.map(SyncLists.PresetContent.init) || selected?.id != currentPreset?.id {
            currentPreset = selected
            identifiers = loadIdentifiers()
        }
        presetEvents.send(.presetsReplaced)
    }
    
    /// The saved version of a preset that has just been changed
    private func showChange(ofPresetWithId presetId: String) {
        guard let preset = preferences.getAllPresets().first(where: { $0.id == presetId }) else { return }
        if preset.isSelected || currentPreset?.id == presetId {
            currentPreset = preset
            identifiers = loadIdentifiers()
        }
    }
    
    // MARK: - Selected Preset Access
    
    /// Gets the currently selected preset
    /// - Returns: The currently selected preset, or nil if none is selected
    func getSelectedPreset() -> FeedPreset? {
        let preset = preferences.getSelectedPreset()
        // Update currentPreset if it's different
        if preset?.id != currentPreset?.id {
            currentPreset = preset
            identifiers = loadIdentifiers()
        }
        return preset
    }
    
    /// Checks if an identifier is saved in the currently selected preset
    /// - Parameter identifier: The identifier string to check
    /// - Returns: True if the identifier exists in the selected preset
    func contains(identifier: String) -> Bool {
        guard let preset = getSelectedPreset() else {
            return false
        }
        
        return preset.savedIdentifiers.contains(where: { $0.identifier == identifier })
    }
    
    /// Gets all identifiers from the currently selected preset
    /// - Returns: Array of UserSelectedIdentifiers from the selected preset, or empty array if no preset
    func getIdentifiers() -> [UserSelectedIdentifier] {
        guard let preset = getSelectedPreset() else {
            return []
        }
        
        return preset.savedIdentifiers
    }
    
    // MARK: - Identifier Management
    
    /// Adds an identifier to the currently selected preset
    /// - Parameter newIdentifier: The identifier to add
    /// - Returns: True if added successfully, false otherwise
    @discardableResult
    func addIdentifier(_ newIdentifier: UserSelectedIdentifier) -> Bool {
        guard let preset = getSelectedPreset() else {
            logger.error("Cannot add identifier - no preset selected")
            return false
        }
        return addIdentifier(newIdentifier, toPresetWithId: preset.id)
    }
    
    /// Removes an identifier from the currently selected preset
    /// - Parameter id: The id of the identifier to remove
    /// - Returns: True if removed successfully, false otherwise
    @discardableResult
    func removeIdentifier(withId id: String) -> Bool {
        guard let preset = getSelectedPreset() else {
            logger.error("Cannot remove identifier - no preset selected")
            return false
        }
        return removeIdentifier(withId: id, fromPresetWithId: preset.id)
    }
    
    /// Removes an identifier from a specific preset
    /// - Parameters:
    ///   - id: The id of the identifier to remove
    ///   - presetId: The ID of the preset to remove the identifier from
    /// - Returns: True if removed successfully, false otherwise
    @discardableResult
    func removeIdentifier(withId id: String, fromPresetWithId presetId: String) -> Bool {
        guard let video = getIdentifiers(fromPresetWithId: presetId).first(where: { $0.id == id }),
              preferences.removeVideo(video.identifier, fromPreset: presetId) else {
            return false
        }
        showChange(ofPresetWithId: presetId)
        
        // Send Combine event
        presetEvents.send(.identifierRemoved(id: id, presetId: presetId))
        
        return true
    }
    
    // MARK: - Multi-Preset Operations
    
    /// Adds an identifier to a specific preset
    /// - Parameters:
    ///   - identifier: The identifier to add
    ///   - presetId: The ID of the preset to add the identifier to
    /// - Returns: True if added successfully, false otherwise
    @discardableResult
    func addIdentifier(_ identifier: UserSelectedIdentifier, toPresetWithId presetId: String) -> Bool {
        // Not when the preset is gone or has the video already
        guard preferences.addVideo(identifier, toPreset: presetId) else { return false }
        showChange(ofPresetWithId: presetId)
        
        // Send Combine event
        presetEvents.send(.identifierAdded(identifier, presetId: presetId))
        
        return true
    }
    
    /// Gets all identifiers from a specific preset
    /// - Parameter presetId: The ID of the preset to get identifiers from
    /// - Returns: Array of UserSelectedIdentifiers from the preset, or empty array if preset not found
    func getIdentifiers(fromPresetWithId presetId: String) -> [UserSelectedIdentifier] {
        let allPresets = preferences.getAllPresets()
        guard let preset = allPresets.first(where: { $0.id == presetId }) else {
            return []
        }
        
        return preset.savedIdentifiers
    }
}
