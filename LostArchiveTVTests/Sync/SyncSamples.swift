//
//  SyncSamples.swift
//  LostArchiveTVTests
//
//  Short ways to write lists, for the tests of the sync core.
//

import Foundation
#if canImport(LATV)
@testable import LATV
#endif

let syncTestPrefix = "t1."
let syncTestDate = Date(timeIntervalSince1970: 1_800_000_000)

extension FeedPreset {
    static func sync(_ id: String, _ name: String, videos: [String] = [], collections: [String] = [], selected: Bool = false) -> FeedPreset {
        FeedPreset(id: id, name: name, enabledCollections: collections, savedIdentifiers: videos.map { .sync($0) }, isSelected: selected)
    }

    static func alf(_ id: String = "random-alf", selected: Bool = false) -> FeedPreset {
        .sync(id, "ALF", videos: [SyncSeed.alfVideo], selected: selected)
    }

    var videoNames: [String] { savedIdentifiers.map(\.identifier) }
}

extension UserSelectedIdentifier {
    static func sync(_ identifier: String) -> UserSelectedIdentifier {
        UserSelectedIdentifier(id: identifier, identifier: identifier, title: "Title \(identifier)", collection: "avgeeks", fileCount: 1)
    }
}

extension StoredFavorite {
    static func sync(_ identifier: String, date: Double? = 1000, description: String = "Text", address: String? = nil) -> StoredFavorite {
        StoredFavorite(identifier: identifier, collection: "prelinger", title: "Title \(identifier)", description: description,
                       videoURLString: address ?? "https://archive.org/download/\(identifier)/\(identifier).mp4", startPosition: 12.345,
                       timestamp: date.map(Date.init(timeIntervalSinceReferenceDate:)))
    }
}

extension SyncLists {
    static func of(_ presets: [FeedPreset] = [], favorites: [String] = []) -> SyncLists {
        SyncLists(presets: presets, favorites: favorites.map { .sync($0) })
    }

    static var nothing: SyncLists { .of() }

    var favoriteNames: [String] { favorites.map(\.identifier).sorted() }
    func preset(_ id: String) -> FeedPreset? { presets.first { $0.id == id } }
    func named(_ name: String) -> [FeedPreset] { presets.filter { $0.name == name } }
}

extension SyncState {
    /// What a device knows that turned sync on with these lists and found nothing.
    static func started(_ lists: SyncLists, device: DeviceID, now: Date = syncTestDate) -> SyncState {
        SyncStart.apply(.merge, lists: lists, cloud: SyncState(), mine: SyncState(), isFirst: true, seeds: .keep,
                        alfWasDeleted: false, device: device, now: now).state
    }

    var plainLists: SyncLists { lists(keeping: .nothing) }
}

extension DeviceSet {
    /// The complete set of a device
    init(_ device: DeviceID, _ state: SyncState, libraries: [String]? = nil, kind: String = "iPad", without missing: Set<Int> = []) {
        let numbers = (0..<SyncState.pageCount).filter { !missing.contains($0) }
        self.init(device: device, pages: Dictionary(uniqueKeysWithValues: numbers.map {
            ($0, SyncPage(libraries: libraries ?? ["library-\(device)"], kind: kind, written: syncTestDate, state: state.page($0)))
        }))
    }

    func values() throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: pages.map { (SyncKey.page($0.key, of: device, prefix: syncTestPrefix), try SyncPageCoder.data($0.value)) })
    }
}

extension CloudReading {
    init(_ sets: [DeviceSet]) throws {
        self.init(values: try sets.reduce(into: [:]) { $0.merge(try $1.values()) { $1 } }, prefix: syncTestPrefix)
    }
}

/// Random numbers that are the same in every run
struct SyncRandom: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: Int) { state = UInt64(truncatingIfNeeded: seed) &* 7919 &+ 1 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
}
