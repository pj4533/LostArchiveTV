//
//  HomeFeedPool.swift
//  LostArchiveTV
//

import Combine
import Foundation

/// The settings that decide which videos the home feed can offer, and how they start.
struct HomeFeedPool: Equatable {
    var presetID: String?
    var collections: Set<String> = []
    var identifiers: Set<String> = []
    var startsAtBeginning = false

    enum Change: Equatable {
        /// The videos coming up are still right. Saving one more video to the preset is such a change.
        case none
        case removed(Set<String>)
        /// The videos coming up may not belong to the feed any more, or start at the wrong place.
        case replaced
    }

    func change(from old: HomeFeedPool) -> Change {
        // A preset without any content plays everything, so its first entry changes the whole feed
        let wasEmpty = old.collections.isEmpty && old.identifiers.isEmpty
        let isEmpty = collections.isEmpty && identifiers.isEmpty
        guard presetID == old.presetID, collections == old.collections, startsAtBeginning == old.startsAtBeginning,
              isEmpty == wasEmpty else { return .replaced }
        let removed = old.identifiers.subtracting(identifiers)
        return removed.isEmpty ? .none : .removed(removed)
    }

    @MainActor
    static func current() -> HomeFeedPool {
        let usesDefault = HomeFeedPreferences.shared.shouldUseDefaultCollections()
        let preset = usesDefault ? DefaultPreset.getPreset() : HomeFeedPreferences.shared.getSelectedPreset()
        // Without a selected preset, the collections chosen in the settings apply
        let collections = preset?.enabledCollections ?? HomeFeedPreferences.shared.getEnabledCollections()
        return HomeFeedPool(presetID: preset?.id,
                            collections: Set(collections ?? []),
                            identifiers: Set(preset?.savedIdentifiers.map(\.identifier) ?? []),
                            startsAtBeginning: PlaybackPreferences.shared.alwaysStartAtBeginning)
    }

    /// Fires after any of these settings was saved, wherever in the app that happened.
    static func settingsChanges(in defaults: UserDefaults = .app) -> AnyPublisher<Void, Never> {
        Publishers.Merge4(
            defaults.publisher(for: \.FeedPresets).map { _ in () },
            defaults.publisher(for: \.UseDefaultCollections).map { _ in () },
            defaults.publisher(for: \.EnabledCollections).map { _ in () },
            defaults.publisher(for: \.AlwaysStartVideosAtBeginning).map { _ in () }
        )
        .eraseToAnyPublisher()
    }
}

/// For key-value observing, these names must equal the keys under which the settings are stored.
extension UserDefaults {
    @objc fileprivate dynamic var FeedPresets: Data? { data(forKey: "FeedPresets") }
    @objc fileprivate dynamic var EnabledCollections: [String]? { stringArray(forKey: "EnabledCollections") }
    @objc fileprivate dynamic var UseDefaultCollections: Bool { bool(forKey: "UseDefaultCollections") }
    @objc fileprivate dynamic var AlwaysStartVideosAtBeginning: Bool { bool(forKey: "AlwaysStartVideosAtBeginning") }
}
