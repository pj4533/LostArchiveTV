//
//  SyncState.swift
//  LostArchiveTV
//
//  What the devices tell each other about the presets and favorites. See docs/icloud_sync.md.
//

import Foundation

struct SyncedVideo: Codable, Equatable, Comparable {
    var title: String
    var collection: String
    var fileCount: Int

    static func < (left: SyncedVideo, right: SyncedVideo) -> Bool {
        (left.title, left.collection, left.fileCount) < (right.title, right.collection, right.fileCount)
    }
}

struct SyncedFavorite: Codable, Equatable, Comparable {
    var title: String
    var collection: String
    /// `videoURLString`, unchanged
    var address: String
    var start: Double
    /// Seconds since the reference date, which is exact in both directions
    var date: Double?

    static func < (left: SyncedFavorite, right: SyncedFavorite) -> Bool {
        (left.title, left.collection, left.address, left.start, left.date ?? -.infinity)
            < (right.title, right.collection, right.address, right.start, right.date ?? -.infinity)
    }
}

struct PresetEntry: Codable, Equatable {
    var presence: Presence
    var name: Field<String>
    /// The order of the presets. The smallest wins, and it never changes.
    var place: Stamp
    /// By the name of the collection
    var collections: [String: Presence]
    /// By Archive identifier
    var videos: [String: Entry<SyncedVideo>]

    init(name: String, stamp: Stamp) {
        presence = Presence()
        self.name = Field(value: name, stamp: stamp)
        place = stamp
        collections = [:]
        videos = [:]
    }

    mutating func join(_ other: PresetEntry) {
        presence.join(other.presence)
        name.join(other.name)
        place = min(place, other.place)
        collections.merge(other.collections) { $0.joined($1) }
        videos.merge(other.videos) { $0.joined($1) }
    }

    var presentCollections: Set<String> {
        Set(collections.filter { $0.value.isPresent }.keys)
    }

    /// In the order in which they were added
    var presentVideos: [(identifier: String, video: SyncedVideo)] {
        videos
            .compactMap { identifier, entry in entry.presence.firstAdded.map { (identifier, entry.field.value, $0) } }
            .sorted { ($0.2, $0.0) < ($1.2, $1.0) }
            .map { ($0.0, $0.1) }
    }

    /// An empty preset plays everything
    var isEmpty: Bool {
        !collections.values.contains(where: \.isPresent) && !videos.values.contains(where: \.presence.isPresent)
    }
}

/// Everything that is known about both lists. What is missing here is unknown, never deleted.
struct SyncState: Codable, Equatable {
    /// By preset id
    var presets: [String: PresetEntry] = [:]
    /// By Archive identifier
    var favorites: [String: Entry<SyncedFavorite>] = [:]

    mutating func join(_ other: SyncState) {
        presets.merge(other.presets) { $0.joined($1) }
        favorites.merge(other.favorites) { $0.joined($1) }
    }

    func hasPreset(_ id: String) -> Bool { presets[id]?.presence.isPresent == true }
    func hasFavorite(_ identifier: String) -> Bool { favorites[identifier]?.presence.isPresent == true }

    // MARK: - Counts

    /// The highest whole number that JSON carries exactly everywhere
    static let countLimit = 1 << 53

    private var counts: [Int] {
        presets.values.flatMap { preset in
            preset.presence.counts + [preset.name.stamp.count, preset.place.count]
                + preset.collections.values.flatMap(\.counts)
                + preset.videos.values.flatMap { $0.presence.counts + [$0.field.stamp.count] }
        } + favorites.values.flatMap { $0.presence.counts + [$0.field.stamp.count] }
    }

    var highestCount: Int { counts.max() ?? 0 }
    var isValid: Bool { counts.allSatisfy { (0...Self.countLimit).contains($0) } }

    // MARK: - Pages

    static let pageCount = 8

    /// The page that holds a preset or favorite: FNV-1a over the UTF-8 of its key. This must never change.
    static func page(of key: String) -> Int {
        let hash = key.utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return Int(hash % UInt64(pageCount))
    }

    /// A page is a state of its own. One that has not arrived only means less knowledge.
    func page(_ number: Int) -> SyncState {
        SyncState(presets: presets.filter { Self.page(of: $0.key) == number },
                  favorites: favorites.filter { Self.page(of: $0.key) == number })
    }
}

// MARK: - Joining values

protocol Joinable {
    mutating func join(_ other: Self)
}

extension Joinable {
    func joined(_ other: Self) -> Self {
        var result = self
        result.join(other)
        return result
    }
}

extension Presence: Joinable {}
extension Field: Joinable {}
extension Entry: Joinable {}
extension PresetEntry: Joinable {}
extension SyncState: Joinable {}
