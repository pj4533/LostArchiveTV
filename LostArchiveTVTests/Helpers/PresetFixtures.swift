import Combine
import Foundation
@testable import LATV

extension FeedPreset {
    /// A preset for tests, with its name as its id.
    static func test(
        _ name: String,
        collections: [String] = ["test-collection"],
        identifiers: [UserSelectedIdentifier] = [],
        selected: Bool = false
    ) -> FeedPreset {
        FeedPreset(id: name, name: name, enabledCollections: collections,
                   savedIdentifiers: identifiers, isSelected: selected)
    }
}

extension UserSelectedIdentifier {
    static func test(_ id: String, identifier: String? = nil) -> UserSelectedIdentifier {
        UserSelectedIdentifier(id: id, identifier: identifier ?? id, title: "Title \(id)",
                               collection: "test-collection", fileCount: 1)
    }
}

extension HomeFeedPreferences {
    /// Puts another version of a preset in its place, as if it had been saved like this. The app itself only changes
    /// single things of a preset.
    func updatePreset(_ preset: FeedPreset) {
        _ = replacePresets(getAllPresets().map { present in
            if present.id == preset.id { return preset }
            var present = present
            if preset.isSelected { present.isSelected = false }
            return present
        })
    }
}

/// A preset manager with its own storage, plus everything it publishes.
///
/// Events are sent synchronously, so tests can check them without waiting.
@MainActor
final class PresetHarness {
    let storage: TestDefaults
    let preferences: HomeFeedPreferences
    let manager: PresetManager
    private(set) var events: [PresetEvent] = []
    /// Number of identifiers each time `manager.identifiers` is published, starting with the current value
    private(set) var identifierCounts: [Int] = []
    private(set) var publishedPresetIds: [String?] = []
    private var cancellables = Set<AnyCancellable>()

    init(presets: [FeedPreset] = []) throws {
        storage = try TestDefaults()
        preferences = HomeFeedPreferences(defaults: storage.defaults)
        presets.forEach(preferences.addPreset)
        manager = PresetManager(preferences: preferences)

        manager.presetEvents.sink { [weak self] in self?.events.append($0) }.store(in: &cancellables)
        manager.$identifiers.sink { [weak self] in self?.identifierCounts.append($0.count) }.store(in: &cancellables)
        manager.$currentPreset.sink { [weak self] in self?.publishedPresetIds.append($0?.id) }.store(in: &cancellables)
    }

    /// The presets as the app would read them after a relaunch
    func presetsAfterRelaunch() -> [FeedPreset] {
        HomeFeedPreferences(defaults: storage.defaults).getAllPresets()
    }

    func savedPreset(_ id: String) -> FeedPreset? {
        presetsAfterRelaunch().first { $0.id == id }
    }
}
