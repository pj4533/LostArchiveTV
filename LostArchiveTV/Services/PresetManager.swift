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
        
        // Update currentPreset
        currentPreset = preset
        
        // Send presetChanged event
        presetEvents.send(.presetChanged(preset))
        
        // Update identifiers array
        identifiers = loadIdentifiers()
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
        
        var updatedPreset = preset
        
        // Don't add duplicates
        guard !updatedPreset.savedIdentifiers.contains(where: { $0.identifier == newIdentifier.identifier }) else {
            return false
        }
        
        updatedPreset.savedIdentifiers.append(newIdentifier)
        preferences.updatePreset(updatedPreset)
        
        // Update current preset if this is the selected one
        if updatedPreset.isSelected {
            currentPreset = updatedPreset
        }
        
        // Send Combine event and update published identifiers
        presetEvents.send(.identifierAdded(newIdentifier, presetId: preset.id))
        identifiers = loadIdentifiers()
        
        return true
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
        
        var updatedPreset = preset
        
        // Check if the identifier exists before trying to remove
        guard updatedPreset.savedIdentifiers.contains(where: { $0.id == id }) else {
            return false
        }
        
        updatedPreset.savedIdentifiers.removeAll(where: { $0.id == id })
        preferences.updatePreset(updatedPreset)
        
        // Update current preset if this is the selected one
        if updatedPreset.isSelected {
            currentPreset = updatedPreset
        }
        
        // Send Combine event and update published identifiers
        presetEvents.send(.identifierRemoved(id: id, presetId: preset.id))
        identifiers = loadIdentifiers()
        
        return true
    }
    
    /// Removes an identifier from a specific preset
    /// - Parameters:
    ///   - id: The id of the identifier to remove
    ///   - presetId: The ID of the preset to remove the identifier from
    /// - Returns: True if removed successfully, false otherwise
    @discardableResult
    func removeIdentifier(withId id: String, fromPresetWithId presetId: String) -> Bool {
        let allPresets = preferences.getAllPresets()
        guard let presetIndex = allPresets.firstIndex(where: { $0.id == presetId }) else {
            logger.error("Cannot remove identifier - preset with ID \(presetId) not found")
            return false
        }
        
        var updatedPreset = allPresets[presetIndex]
        
        // Check if the identifier exists before trying to remove
        guard updatedPreset.savedIdentifiers.contains(where: { $0.id == id }) else {
            return false
        }
        
        updatedPreset.savedIdentifiers.removeAll(where: { $0.id == id })
        preferences.updatePreset(updatedPreset)
        
        // Update current preset if we're removing from the selected preset
        if let selected = currentPreset, selected.id == presetId {
            currentPreset = updatedPreset
            identifiers = loadIdentifiers()
        }
        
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
        let allPresets = preferences.getAllPresets()
        guard let presetIndex = allPresets.firstIndex(where: { $0.id == presetId }) else {
            logger.error("Cannot add identifier - preset with ID \(presetId) not found")
            return false
        }
        
        var updatedPreset = allPresets[presetIndex]
        
        // Don't add duplicates
        guard !updatedPreset.savedIdentifiers.contains(where: { $0.identifier == identifier.identifier }) else {
            return false
        }
        
        updatedPreset.savedIdentifiers.append(identifier)
        preferences.updatePreset(updatedPreset)
        
        // Update current preset if we're adding to the selected preset
        if let selected = currentPreset, selected.id == presetId {
            currentPreset = updatedPreset
            identifiers = loadIdentifiers()
        }
        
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
