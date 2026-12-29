//
//  SyncLists.swift
//  LostArchiveTV
//
//  Between the saved lists of the app and the state that is synced.
//

import Foundation

/// Both lists as the app saves them. They stay the original: iCloud only carries messages about them.
struct SyncLists {
    var presets: [FeedPreset]
    var favorites: [StoredFavorite]
}

/// The presets that the app makes by itself.
enum SyncSeed {
    /// The id of the ALF preset, the same on every device
    static let alfID = "alf-preset"
    static let alfVideo = "ALF-The-Complete-Series"
    /// The id of the empty "Current" that the app makes when the last preset was deleted. The same on every device, or each
    /// device would send one of its own.
    static let currentID = "current-preset"

    static func isALF(_ preset: FeedPreset) -> Bool {
        preset.id == alfID || (preset.name == "ALF" && preset.savedIdentifiers.contains { $0.identifier == alfVideo })
    }

    static func isUntouchedALF(_ preset: FeedPreset) -> Bool {
        isALF(preset) && preset.name == "ALF" && preset.enabledCollections.isEmpty
            && preset.savedIdentifiers.map(\.identifier) == [alfVideo]
    }

    static func isEmptyCurrent(_ preset: FeedPreset) -> Bool {
        preset.name == "Current" && preset.enabledCollections.isEmpty && preset.savedIdentifiers.isEmpty
    }

    /// The app made it, and the user has put nothing into it
    static func isUntouched(_ preset: FeedPreset) -> Bool { isUntouchedALF(preset) || isEmptyCurrent(preset) }
}

/// Something that leaves a list.
enum SyncRemoval: Codable, Hashable {
    case preset(String)
    case video(String, preset: String)
    case collection(String, preset: String)
    case favorite(String)

    /// The preset that it is, or that it is in
    var presetID: String? {
        switch self {
        case .preset(let id), .video(_, let id), .collection(_, let id): id
        case .favorite: nil
        }
    }
}

// MARK: - Comparing Lists

extension SyncedVideo {
    init(_ video: UserSelectedIdentifier) {
        self.init(title: video.title, collection: video.collection, fileCount: video.fileCount)
    }
}

extension SyncedFavorite {
    init(_ favorite: StoredFavorite) {
        // JSON can't hold NaN or infinity, and one bad number would stop everything from being synced
        let date = favorite.timestamp?.timeIntervalSinceReferenceDate
        self.init(title: favorite.title, collection: favorite.collection, address: favorite.videoURLString,
                  start: favorite.startPosition.isFinite ? favorite.startPosition : 0,
                  date: date?.isFinite == true ? date : nil)
    }
}

extension SyncLists {
    /// What is synced of a preset. `FeedPreset.==` only compares the id.
    struct PresetContent: Equatable {
        var name: String
        var collections: Set<String>
        var videos: [String: SyncedVideo]

        init(_ preset: FeedPreset) {
            name = preset.name
            collections = Set(preset.enabledCollections)
            videos = Dictionary(preset.savedIdentifiers.map { ($0.identifier, SyncedVideo($0)) }, uniquingKeysWith: { first, _ in first })
        }
    }

    var presetContents: [String: PresetContent] {
        Dictionary(presets.map { ($0.id, PresetContent($0)) }, uniquingKeysWith: { first, _ in first })
    }

    var favoriteContents: [String: SyncedFavorite] {
        Dictionary(favorites.map { ($0.identifier, SyncedFavorite($0)) }, uniquingKeysWith: { first, _ in first })
    }

    /// Compares everything that is synced. The order, the selected preset and the descriptions are not.
    func sameContent(as other: SyncLists) -> Bool {
        presetContents == other.presetContents && favoriteContents == other.favoriteContents
    }

    /// Compares every field and the order. Decides whether the lists have to be saved.
    func sameStored(as other: SyncLists) -> Bool {
        samePresetsStored(as: other) && sameFavoritesStored(as: other)
    }

    func samePresetsStored(as other: SyncLists) -> Bool {
        presets.elementsEqual(other.presets) { left, right in
            left.id == right.id && left.name == right.name && left.isSelected == right.isSelected
                && left.enabledCollections == right.enabledCollections
                && left.savedIdentifiers.elementsEqual(right.savedIdentifiers) {
                    $0.id == $1.id && $0.identifier == $1.identifier && SyncedVideo($0) == SyncedVideo($1)
                }
        }
    }

    func sameFavoritesStored(as other: SyncLists) -> Bool {
        favorites.elementsEqual(other.favorites) { left, right in
            left.identifier == right.identifier && left.title == right.title && left.collection == right.collection
                && left.description == right.description && left.videoURLString == right.videoURLString
                && left.startPosition == right.startPosition && left.timestamp == right.timestamp
        }
    }

    /// Whether the user has put nothing into these lists yet
    var isNothing: Bool { favorites.isEmpty && presets.allSatisfy(SyncSeed.isUntouched) }
}

// MARK: - Changing a State

extension SyncState {
    /// What happens to presets that the app has made by itself, while nobody has put anything into them
    enum Seeds {
        /// They are treated like any other preset
        case keep
        /// They change nothing in a preset that the state has
        case giveWay
        /// And an ALF stays away when the state knows about one that was deleted
        case skipKnown
        /// And they are only kept when the state has them too
        case leaveOut
    }

    /// Adds what is new or changed in `lists` since `base`. Never removes: what is missing in `lists` says nothing.
    ///
    /// - Parameters:
    ///   - incoming: What a cycle was bringing when it was stopped. It is no edit of the user either.
    ///   - everything: Adds every item again, so that no removal that has not seen this device can take it.
    /// - Returns: The ids of the presets that were left out, see `Seeds`
    @discardableResult
    mutating func absorb(_ lists: SyncLists, base: SyncState, incoming: SyncState?, ticker: inout Ticker,
                         everything: Bool, seeds: Seeds, knownNames: [String: String] = [:]) -> Set<String> {
        let leftOut = lists.presets.filter { preset in
            !absorb(preset, base: base, incoming: incoming, ticker: &ticker, everything: everything, seeds: seeds,
                    knownName: knownNames[preset.id])
        }
        // The list has the newest first
        for favorite in lists.favorites.reversed() {
            let key = favorite.identifier
            let isPresent = hasFavorite(key)
            let isKnown = base.hasFavorite(key) || incoming?.hasFavorite(key) == true
            guard everything || !(isKnown || isPresent) else { continue }

            let stamp = ticker.next()
            var entry = favorites[key] ?? Entry(presence: Presence(), field: Field(value: SyncedFavorite(favorite), stamp: stamp))
            if !isPresent { entry.field = Field(value: SyncedFavorite(favorite), stamp: stamp) }
            entry.presence.add(stamp)
            favorites[key] = entry
        }
        return Set(leftOut.map(\.id))
    }

    /// - Returns: False when the preset was left out
    private mutating func absorb(_ preset: FeedPreset, base: SyncState, incoming: SyncState?, ticker: inout Ticker,
                                 everything: Bool, seeds: Seeds, knownName: String?) -> Bool {
        let key = preset.id
        let isKnown = base.hasPreset(key) || incoming?.hasPreset(key) == true
        if seeds != .keep, !isKnown, SyncSeed.isUntouched(preset) {
            // The app made it, so it is no edit of what somebody has made of the same preset
            if hasPreset(key) || seeds == .leaveOut { return false }
            if seeds == .skipKnown, SyncSeed.isUntouchedALF(preset), presets[key] != nil { return false }
        }

        var entry = presets[key] ?? PresetEntry(name: preset.name, stamp: ticker.next())
        // The preset was deleted and is made again under its id. What it held then was deleted with it.
        let isBack = !isKnown && presets[key] != nil && !entry.presence.isPresent
        if isBack { entry.removeContents() }
        let earlier = isBack ? [] : [base.presets[key], incoming?.presets[key]].compactMap { $0 }
        var isChanged = everything || !(isKnown || entry.presence.isPresent)

        // A name that this device already had when it last synced is no rename, so the other name is the newer one
        if entry.name.value != preset.name, preset.name != knownName, !earlier.contains(where: { $0.name.value == preset.name }) {
            entry.name = Field(value: preset.name, stamp: ticker.next())
            isChanged = true
        }
        for name in preset.enabledCollections {
            let isThere = entry.collections[name]?.isPresent == true
                || earlier.contains { $0.collections[name]?.isPresent == true }
            guard everything || !isThere else { continue }
            entry.collections[name, default: Presence()].add(ticker.next())
            isChanged = true
        }
        for video in preset.savedIdentifiers {
            let isPresent = entry.videos[video.identifier]?.presence.isPresent == true
            let isThere = isPresent || earlier.contains { $0.videos[video.identifier]?.presence.isPresent == true }
            guard everything || !isThere else { continue }
            entry.addVideo(video.identifier, SyncedVideo(video), stamp: ticker.next())
            isChanged = true
        }
        // An edit beats a deletion that has not seen it
        if isChanged { entry.presence.add(ticker.next()) }
        presets[key] = entry
        return true
    }

    /// Marks something as removed. An item that is not known has no additions, so nothing happens.
    mutating func remove(_ removal: SyncRemoval) {
        switch removal {
        case .preset(let id): presets[id]?.presence.remove()
        case .video(let identifier, let id): presets[id]?.videos[identifier]?.presence.remove()
        case .collection(let name, let id): presets[id]?.collections[name]?.remove()
        case .favorite(let identifier): favorites[identifier]?.presence.remove()
        }
    }

    /// Whether the state knows that this was removed, or that the preset around it was.
    func isRemoved(_ removal: SyncRemoval) -> Bool {
        switch removal {
        case .preset(let id):
            return presets[id]?.presence.isRemoved == true
        case .video(let identifier, let id):
            return isRemoved(.preset(id)) || presets[id]?.videos[identifier]?.presence.isRemoved == true
        case .collection(let name, let id):
            return isRemoved(.preset(id)) || presets[id]?.collections[name]?.isRemoved == true
        case .favorite(let identifier):
            return favorites[identifier]?.presence.isRemoved == true
        }
    }

    /// A new addition for something that the state knows and that is gone. This is "Keep Them".
    mutating func revive(_ removal: SyncRemoval, ticker: inout Ticker) {
        switch removal {
        case .preset(let id):
            guard presets[id]?.presence.isPresent == false else { return }
            presets[id]?.presence.add(ticker.next())
        case .video(let identifier, let id):
            guard presets[id]?.videos[identifier]?.presence.isPresent == false else { return }
            presets[id]?.videos[identifier]?.presence.add(ticker.next())
        case .collection(let name, let id):
            guard presets[id]?.collections[name]?.isPresent == false else { return }
            presets[id]?.collections[name]?.add(ticker.next())
        case .favorite(let identifier):
            guard favorites[identifier]?.presence.isPresent == false else { return }
            favorites[identifier]?.presence.add(ticker.next())
        }
    }

    /// Adds everything in `lists` again, which the state must know. A removal that has not seen this can't take it then.
    mutating func addAgain(_ lists: SyncLists, ticker: inout Ticker) {
        for preset in lists.presets {
            for name in preset.enabledCollections { presets[preset.id]?.collections[name]?.add(ticker.next()) }
            for video in preset.savedIdentifiers { presets[preset.id]?.videos[video.identifier]?.presence.add(ticker.next()) }
            presets[preset.id]?.presence.add(ticker.next())
        }
        for favorite in lists.favorites { favorites[favorite.identifier]?.presence.add(ticker.next()) }
    }

    /// Presets of `old` that go on in `new` under another id: another device has joined two of the same name (`fold`).
    /// The one that stays then knows everything that was in the other. By old id.
    func joins(from old: SyncLists, to new: SyncLists) -> [String: String] {
        let left = Set(new.presets.map(\.id))
        var joins: [String: String] = [:]
        for preset in old.presets where !left.contains(preset.id) {
            let isEmpty = preset.enabledCollections.isEmpty && preset.savedIdentifiers.isEmpty
            let name = Self.comparable(preset.name)
            joins[preset.id] = new.presets.first { other in
                guard Self.comparable(other.name) == name, let entry = presets[other.id], entry.isEmpty == isEmpty else { return false }
                return preset.savedIdentifiers.allSatisfy { entry.videos[$0.identifier] != nil }
                    && preset.enabledCollections.allSatisfy { entry.collections[$0] != nil }
            }?.id
        }
        return joins
    }

    /// Joins two presets. The target gets what only the other one has, as new additions, and then the other one goes.
    ///
    /// Only for `SyncStart`, after the user has confirmed it.
    mutating func fold(_ other: String, into target: String, ticker: inout Ticker) {
        guard other != target, let source = presets[other], var entry = presets[target] else { return }

        for name in source.presentCollections.sorted() where entry.collections[name]?.isPresent != true {
            entry.collections[name, default: Presence()].add(ticker.next())
        }
        for (identifier, video) in source.presentVideos where entry.videos[identifier]?.presence.isPresent != true {
            entry.addVideo(identifier, video, stamp: ticker.next())
        }
        entry.presence.add(ticker.next())
        presets[target] = entry
        remove(.preset(other))
    }

    /// Makes the state say exactly what is in `lists`, where every item must already be present.
    ///
    /// - Parameter renaming: Writes every name again, so that a rename that has not arrived yet does not win.
    mutating func match(_ lists: SyncLists, renaming: Bool, ticker: inout Ticker) {
        let wanted = lists.presetContents
        for (id, entry) in presets where entry.presence.isPresent {
            if let preset = wanted[id] {
                match(id, preset, renaming: renaming, ticker: &ticker)
            } else {
                remove(.preset(id))
            }
        }

        let wantedFavorites = lists.favoriteContents
        for (identifier, entry) in favorites where entry.presence.isPresent {
            if let favorite = wantedFavorites[identifier] {
                if favorite != entry.field.value {
                    favorites[identifier]?.field = Field(value: favorite, stamp: ticker.next())
                }
            } else if URL(string: entry.field.value.address) != nil {
                // One without a usable address is in no list, so nobody decided about it
                remove(.favorite(identifier))
            }
        }
    }
}

extension SyncState {
    /// Makes one preset say exactly `preset`, of which everything must already be present.
    mutating func match(_ id: String, _ preset: SyncLists.PresetContent, renaming: Bool, ticker: inout Ticker) {
        guard let entry = presets[id] else { return }
        if renaming || entry.name.value != preset.name {
            presets[id]?.name = Field(value: preset.name, stamp: ticker.next())
        }
        for name in entry.presentCollections.subtracting(preset.collections) {
            remove(.collection(name, preset: id))
        }
        for (identifier, video) in entry.presentVideos {
            if let wantedVideo = preset.videos[identifier] {
                if wantedVideo != video {
                    presets[id]?.videos[identifier]?.field = Field(value: wantedVideo, stamp: ticker.next())
                }
            } else {
                remove(.video(identifier, preset: id))
            }
        }
    }
}

extension PresetEntry {
    /// Marks every video and collection as removed
    mutating func removeContents() {
        for name in collections.keys { collections[name]?.remove() }
        for identifier in videos.keys { videos[identifier]?.presence.remove() }
    }

    /// A video that comes back after it was removed gets new details, one that is there keeps its own.
    mutating func addVideo(_ identifier: String, _ video: SyncedVideo, stamp: Stamp) {
        var entry = videos[identifier] ?? Entry(presence: Presence(), field: Field(value: video, stamp: stamp))
        if !entry.presence.isPresent { entry.field = Field(value: video, stamp: stamp) }
        entry.presence.add(stamp)
        videos[identifier] = entry
    }
}

// MARK: - From a State to Lists

extension SyncState {
    /// The lists that a device should have. What is not synced comes from its own lists.
    ///
    /// A favorite whose address is no URL can't be shown, and the app drops it when it loads the list.
    /// It is left out, or every cycle would save it again. One that is already in the list stays.
    func lists(keeping local: SyncLists) -> SyncLists {
        let localPresets = Dictionary(local.presets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let localFavorites = Dictionary(local.favorites.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })

        var newPresets = presets
            .filter { $0.value.presence.isPresent }
            .sorted { ($0.value.place, $0.key) < ($1.value.place, $1.key) }
            .map { id, entry in
                let present = entry.presentCollections
                let kept = (localPresets[id]?.enabledCollections ?? []).filter(present.contains)
                return FeedPreset(
                    id: id,
                    name: entry.name.value,
                    enabledCollections: kept + present.subtracting(kept).sorted(),
                    savedIdentifiers: entry.presentVideos.map { identifier, video in
                        UserSelectedIdentifier(id: identifier, identifier: identifier, title: video.title,
                                               collection: video.collection, fileCount: video.fileCount)
                    }
                )
            }
        if let selected = Self.selection(in: newPresets, was: local.presets.first(where: \.isSelected)) {
            newPresets[selected].isSelected = true
        }

        let newFavorites = favorites
            .filter { $0.value.presence.isPresent }
            .filter { URL(string: $0.value.field.value.address) != nil || localFavorites[$0.key] != nil }
            .sorted { left, right in
                let leftDate = left.value.field.value.date ?? -.infinity
                let rightDate = right.value.field.value.date ?? -.infinity
                return leftDate == rightDate ? left.key < right.key : leftDate > rightDate
            }
            .map { identifier, entry in
                let favorite = entry.field.value
                return StoredFavorite(
                    identifier: identifier,
                    collection: favorite.collection,
                    title: favorite.title,
                    description: localFavorites[identifier]?.description ?? "",
                    videoURLString: favorite.address,
                    startPosition: favorite.start,
                    timestamp: favorite.date.map(Date.init(timeIntervalSinceReferenceDate:))
                )
            }
        return SyncLists(presets: newPresets, favorites: newFavorites)
    }

    /// The preset that was selected, else the only one with its name, else the choice of `ensurePresetSelected`.
    private static func selection(in presets: [FeedPreset], was selected: FeedPreset?) -> Int? {
        if let selected {
            if let same = presets.firstIndex(where: { $0.id == selected.id }) { return same }
            let name = comparable(selected.name)
            let namesakes = presets.indices.filter { comparable(presets[$0].name) == name }
            if namesakes.count == 1 { return namesakes.first }
        }
        return presets.firstIndex { $0.name == "ALF" } ?? presets.indices.first
    }

    /// Names are the same when they only differ in case or in the space around them
    static func comparable(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
