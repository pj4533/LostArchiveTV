//
//  IdentifiersSettingsViewModel.swift
//  LostArchiveTV
//
//  Created by Claude on 5/9/25.
//

import Foundation
import SwiftUI
import OSLog
import Combine

@MainActor
class IdentifiersSettingsViewModel: ObservableObject {
    @Published var identifiers: [UserSelectedIdentifier] = []
    @Published var searchText: String = ""
    
    private let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "IdentifiersSettings")
    private let presetManager: PresetManager
    
    private var changes: AnyCancellable?
    
    // Reference to the preset being viewed
    var preset: FeedPreset?
    
    var filteredIdentifiers: [UserSelectedIdentifier] {
        if searchText.isEmpty {
            return identifiers
        } else {
            return identifiers.filter { 
                $0.title.lowercased().contains(searchText.lowercased()) ||
                $0.identifier.lowercased().contains(searchText.lowercased())
            }
        }
    }
    
    // Default init for currently selected preset's identifiers
    init(presetManager: PresetManager? = nil) {
        self.presetManager = presetManager ?? .shared
        loadIdentifiers()
        followPreset()
    }
    
    // Init with a specific preset reference
    init(preset: FeedPreset, presetManager: PresetManager? = nil) {
        self.presetManager = presetManager ?? .shared
        self.preset = preset
        self.identifiers = preset.savedIdentifiers
        followPreset()
    }
    
    // The + button, another window or another device can change the preset while it is on screen
    private func followPreset() {
        changes = presetManager.presetEvents.sink { [weak self] event in
            switch event {
            case .presetsReplaced:
                self?.loadIdentifiers()
            case .identifierAdded(_, let presetId), .identifierRemoved(_, let presetId):
                if self?.preset == nil || self?.preset?.id == presetId { self?.loadIdentifiers() }
            case .presetChanged, .collectionsUpdated:
                break
            }
        }
    }
    
    func loadIdentifiers() {
        if let preset = preset {
            // If we have a specific preset, reload it to get latest data
            let allPresets = presetManager.preferences.getAllPresets()
            if let updatedPreset = allPresets.first(where: { $0.id == preset.id }) {
                self.preset = updatedPreset
                self.identifiers = updatedPreset.savedIdentifiers
            } else {
                // Preset was deleted?
                self.identifiers = []
            }
        } else {
            // Otherwise load from the currently selected preset
            self.identifiers = presetManager.getIdentifiers()
        }
    }
    
    func removeIdentifier(_ id: String) {
        // If we're viewing a specific preset, use the specific preset removal method
        if let preset = preset {
            presetManager.removeIdentifier(withId: id, fromPresetWithId: preset.id)
            // Reload identifiers to get updated state
            loadIdentifiers()
        } else {
            // Otherwise remove from the currently selected preset
            presetManager.removeIdentifier(withId: id)
            // Reload identifiers from the current preset
            self.identifiers = presetManager.getIdentifiers()
        }
    }
}