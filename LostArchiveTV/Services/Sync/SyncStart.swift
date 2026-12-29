//
//  SyncStart.swift
//  LostArchiveTV
//
//  What happens when sync is turned on, or when another library of the user turns up later.
//  All three choices are worked out in full before the user is asked, so the numbers shown are those of what will happen.
//

import Foundation

enum SyncChoice: CaseIterable {
    case merge, useCloud, useDevice
}

struct SyncCounts: Equatable {
    var presets: Int
    var favorites: Int
}

extension SyncLists {
    var counts: SyncCounts { SyncCounts(presets: presets.count, favorites: favorites.count) }
}

/// The differences between two versions of the lists. Compares the contents of presets, not just their ids.
struct SyncChanges: Equatable {
    // Names of presets
    var presetsAdded: [String] = []
    var presetsRemoved: [String] = []
    /// Two presets of the same name that became one
    var presetsJoined: [String] = []
    var presetsChanged: [String] = []
    // Only in presets that stay
    var videosAdded = 0
    var videosRemoved = 0
    var collectionsAdded = 0
    var collectionsRemoved = 0
    var favoritesAdded = 0
    var favoritesRemoved = 0
    /// Favorites with another title, address, position or date
    var favoritesChanged = 0
    /// By the id of the preset
    var videosRemovedByPreset: [String: Int] = [:]
    /// Everything that goes. With a preset, that is also each thing in it: it can have a removal of its own.
    var removals: [SyncRemoval] = []

    /// - Parameter joins: Presets that go on under another id, see `SyncState.joins`. They are not removed.
    init(from old: SyncLists, to new: SyncLists, joins: [String: String] = [:]) {
        let before = old.presetContents
        let after = new.presetContents
        let targets = Set(joins.values)
        presetsAdded = new.presets.filter { before[$0.id] == nil && !targets.contains($0.id) }.map(\.name)
        presetsJoined = old.presets.filter { joins[$0.id] != nil }.map(\.name)

        for preset in old.presets {
            guard let was = before[preset.id] else { continue }
            let id = joins[preset.id] ?? preset.id
            guard let now = after[id] else {
                presetsRemoved.append(preset.name)
                removals.append(.preset(id))
                removals += was.videos.keys.sorted().map { .video($0, preset: id) }
                removals += was.collections.sorted().map { .collection($0, preset: id) }
                continue
            }
            if was != now { presetsChanged.append(now.name) }

            let lostVideos = Set(was.videos.keys).subtracting(now.videos.keys)
            let lostCollections = was.collections.subtracting(now.collections)
            videosAdded += Set(now.videos.keys).subtracting(was.videos.keys).count
            videosRemoved += lostVideos.count
            collectionsAdded += now.collections.subtracting(was.collections).count
            collectionsRemoved += lostCollections.count
            if !lostVideos.isEmpty { videosRemovedByPreset[id] = lostVideos.count }
            removals += lostVideos.sorted().map { .video($0, preset: id) }
            removals += lostCollections.sorted().map { .collection($0, preset: id) }
        }

        let favoritesBefore = old.favoriteContents
        let favoritesAfter = new.favoriteContents
        let lostFavorites = Set(favoritesBefore.keys).subtracting(favoritesAfter.keys)
        favoritesAdded = Set(favoritesAfter.keys).subtracting(favoritesBefore.keys).count
        favoritesRemoved = lostFavorites.count
        favoritesChanged = favoritesBefore.filter { key, was in favoritesAfter[key].map { $0 != was } ?? false }.count
        removals += lostFavorites.sorted().map { .favorite($0) }
    }

    var removesSomething: Bool { !removals.isEmpty }

    var isEmpty: Bool {
        !removesSomething && presetsAdded.isEmpty && presetsJoined.isEmpty && presetsChanged.isEmpty
            && favoritesAdded == 0 && favoritesChanged == 0
    }
}

struct SyncOutcome {
    var lists: SyncLists
    var state: SyncState
    /// What changes on this device
    var here: SyncChanges
    /// What changes on the devices whose lists were found in iCloud
    var elsewhere: SyncChanges
    /// What was deleted there and comes back
    var bringsBack: SyncCounts
}

struct SyncPreview {
    var here: SyncCounts
    var cloud: SyncCounts
    /// Only `.merge` while something is still loading
    var outcomes: [SyncChoice: SyncOutcome]
    var isIncomplete: Bool
    /// Other devices already sync with this one, so they follow every choice
    var othersInMyLibrary: Bool
    /// Everything that the numbers were made from. An answer only counts while this is unchanged.
    var basis: Data

    /// What the user can pick from. A choice that gives the same as merging is left out.
    var offered: [SyncChoice] {
        guard let merged = outcomes[.merge]?.lists else { return [] }
        return SyncChoice.allCases.filter { choice in
            choice == .merge || outcomes[choice].map { !$0.lists.sameContent(as: merged) } ?? false
        }
    }
}

enum SyncDecision {
    case nothingFound
    case needsNewerApp
    /// Both sides have the same. Nothing to ask.
    case same(SyncOutcome)
    /// The device has nothing yet. Nothing to ask.
    case takeCloud(SyncOutcome)
    case ask(SyncPreview)
}

enum SyncStart {
    /// Works out one choice. Changes nothing.
    ///
    /// - Parameters:
    ///   - cloud: The sets to decide about, joined
    ///   - mine: What the library of this device knows. Empty while sync is off.
    ///   - isFirst: Sync is being turned on
    ///   - alfWasDeleted: The user deleted the ALF preset on this device at some time
    ///   - isAnswer: False when the user is not asked
    ///   - knownNames: `SyncMemory.namesWhenOff`. Merging keeps iCloud's name for a preset that still has its name from then.
    static func apply(_ choice: SyncChoice, lists: SyncLists, cloud: SyncState, mine: SyncState, isFirst: Bool,
                      seeds: SyncState.Seeds, alfWasDeleted: Bool, isAnswer: Bool = true, knownNames: [String: String] = [:],
                      device: DeviceID, now: Date) -> SyncOutcome {
        var state = cloud.joined(mine)
        var ticker = Ticker(after: state, now: now, device: device)
        let pairing = Pairing(lists: lists, cloud: cloud, mine: mine, folds: choice != .useCloud)
        let nothing = SyncLists(presets: [], favorites: [])
        let cloudLists = cloud.lists(keeping: nothing)

        // An addition of this device that is gone at once. It covers no addition of anybody else, so it removes nothing.
        if alfWasDeleted, state.presets[SyncSeed.alfID] == nil {
            var entry = PresetEntry(name: "ALF", stamp: ticker.next())
            entry.presence.add(ticker.next())
            entry.presence.remove()
            state.presets[SyncSeed.alfID] = entry
        }

        switch choice {
        case .merge:
            for fold in pairing.folds { state.fold(fold.other, into: fold.target, ticker: &ticker) }
            // Nothing may go, also when another device answers with "Use iCloud" at the same time. The price: something that
            // was deleted there, and is still shown here, comes back.
            if isAnswer, !isFirst { state.addAgain(pairing.renamed(cloudLists), ticker: &ticker) }
            // A preset of the app that nobody has touched on one side is no edit of what the other side has made of it
            for id in [SyncSeed.alfID, SyncSeed.currentID] {
                guard let here = pairing.lists.presets.first(where: { $0.id == id }),
                      let there = cloudLists.presets.first(where: { $0.id == id }),
                      SyncSeed.isUntouched(here) != SyncSeed.isUntouched(there) else { continue }
                let made = SyncSeed.isUntouched(here) ? there : here
                state.match(id, SyncLists.PresetContent(made), renaming: false, ticker: &ticker)
            }
            state.absorb(pairing.lists, base: mine, incoming: nil, ticker: &ticker, everything: isFirst, seeds: seeds,
                         knownNames: knownNames)
        case .useCloud:
            // Added again first, like below: the other side may be choosing the same
            state.absorb(cloudLists, base: SyncState(), incoming: nil, ticker: &ticker, everything: !isFirst, seeds: .keep)
            state.match(cloudLists, renaming: false, ticker: &ticker)
        case .useDevice:
            for fold in pairing.folds { state.fold(fold.other, into: fold.target, ticker: &ticker) }
            // Added again first: without that, two devices that both choose this would empty each other
            state.absorb(pairing.lists, base: SyncState(), incoming: nil, ticker: &ticker, everything: true, seeds: .keep)
            state.match(pairing.lists, renaming: true, ticker: &ticker)
        }

        let result = state.lists(keeping: pairing.lists)
        var before = pairing.lists
        // Presets that the app has made by itself are nothing that the user could miss
        if choice == .merge, seeds != .keep {
            let after = result.presetContents
            before.presets.removeAll { SyncSeed.isUntouched($0) && after[$0.id] != SyncLists.PresetContent($0) }
        }
        var here = SyncChanges(from: before, to: result)
        var elsewhere = SyncChanges(from: pairing.renamed(cloudLists), to: result)
        here.presetsJoined = pairing.joined
        elsewhere.presetsJoined = pairing.joined
        let bringsBack = SyncCounts(presets: result.presets.filter { cloud.isRemoved(.preset($0.id)) }.count,
                                    favorites: result.favorites.filter { cloud.isRemoved(.favorite($0.identifier)) }.count)
        return SyncOutcome(lists: result, state: state, here: here, elsewhere: elsewhere, bringsBack: bringsBack)
    }

    /// Whether the user has to be asked, and what each answer would do.
    ///
    /// - Parameter sets: The sets to decide about: all of them when sync is off, the foreign ones when it is on
    static func decide(lists: SyncLists, sets: [DeviceSet], mine: SyncState, isFirst: Bool, reading: CloudReading,
                       alfWasDeleted: Bool, knownNames: [String: String] = [:], device: DeviceID, now: Date) -> SyncDecision {
        if reading.needsNewerApp { return .needsNewerApp }
        if sets.isEmpty { return .nothingFound }

        let cloud = sets.state
        let cloudLists = cloud.lists(keeping: SyncLists(presets: [], favorites: []))
        func outcome(_ choice: SyncChoice, seeds: SyncState.Seeds = .giveWay, isAnswer: Bool = true) -> SyncOutcome {
            apply(choice, lists: lists, cloud: cloud, mine: mine, isFirst: isFirst, seeds: seeds,
                  alfWasDeleted: alfWasDeleted, isAnswer: isAnswer, knownNames: knownNames, device: device, now: now)
        }
        func ask(_ choices: [SyncChoice], isIncomplete: Bool) -> SyncDecision {
            let decided = Set(sets.map(\.device)).union([device])
            return .ask(SyncPreview(
                here: lists.counts,
                cloud: cloudLists.counts,
                outcomes: Dictionary(uniqueKeysWithValues: choices.map { ($0, outcome($0)) }),
                isIncomplete: isIncomplete,
                othersInMyLibrary: !isFirst && reading.sets.keys.contains { !decided.contains($0) },
                basis: basis(lists: lists, cloud: cloud, mine: mine)
            ))
        }

        // Presets are only paired by name when all of them are there, and nothing is replaced by a part
        if isIncomplete(sets, in: reading) { return ask([.merge], isIncomplete: true) }

        let pairing = Pairing(lists: lists, cloud: cloud, mine: mine, folds: true)
        if pairing.lists.sameContent(as: pairing.renamed(cloudLists)) { return .same(outcome(.merge, isAnswer: false)) }
        if lists.isNothing { return .takeCloud(outcome(.merge, seeds: .leaveOut, isAnswer: false)) }
        return ask(SyncChoice.allCases, isIncomplete: false)
    }

    static func isIncomplete(_ sets: [DeviceSet], in reading: CloudReading) -> Bool {
        reading.unreadable > 0 || sets.contains { !$0.isComplete }
    }

    private struct Basis: Encodable {
        let presets: [FeedPreset]
        let favorites: [StoredFavorite]
        let cloud: SyncState
        let mine: SyncState
    }

    private static func basis(lists: SyncLists, cloud: SyncState, mine: SyncState) -> Data {
        // Which preset is playing may change while the user reads
        let presets = lists.presets.map { preset in
            var preset = preset
            preset.isSelected = false
            return preset
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let basis = Basis(presets: presets, favorites: lists.favorites, cloud: cloud, mine: mine)
        // When it can't be written down, no answer may count
        return (try? encoder.encode(basis)) ?? Data(UUID().uuidString.utf8)
    }
}

/// Which presets of two libraries are the same one.
///
/// Every device makes its own ALF, and people give presets the same name on two devices. Equal contents say nothing:
/// a new preset starts as a copy of the current one.
private struct Pairing {
    /// The lists of the device with their new ids
    private(set) var lists: SyncLists
    /// Pairs of which both presets were already in iCloud. Every device picks the same target.
    private(set) var folds: [(target: String, other: String)] = []
    /// Names of the presets that were paired by name
    private(set) var joined: [String] = []

    /// - Parameter folds: False when the cloud's preset stays as it is
    init(lists: SyncLists, cloud: SyncState, mine: SyncState, folds mayFold: Bool) {
        self.lists = lists
        let presets = lists.presets
        let alf = presets.firstIndex { $0.id == SyncSeed.alfID }
            ?? presets.firstIndex { SyncSeed.isALF($0) && !mine.hasPreset($0.id) }

        // First all that have the same id, so that no other one with the same name can take it
        var used = Set<String>()
        var unpaired: [Int] = []
        for index in presets.indices {
            var id = index == alf ? SyncSeed.alfID : presets[index].id
            if used.contains(id) || Self.isAnother(presets[index], than: id, in: cloud, mine: mine) { id = UUID().uuidString }
            used.insert(id)
            self.lists.presets[index].id = id
            if !cloud.hasPreset(id) { unpaired.append(index) }
        }

        var free = cloud.presets.filter { $0.value.presence.isPresent && !used.contains($0.key) }
        for index in unpaired {
            let preset = self.lists.presets[index]
            // An empty preset plays everything, so it is never the same as a filled one
            let isEmpty = preset.enabledCollections.isEmpty && preset.savedIdentifiers.isEmpty
            let name = SyncState.comparable(preset.name)
            let twins = free.filter { SyncState.comparable($0.value.name.value) == name && $0.value.isEmpty == isEmpty }
            guard let twin = twins.keys.min() else { continue }

            free[twin] = nil
            joined.append(preset.name)
            if mayFold, mine.hasPreset(preset.id) {
                let target = min(preset.id, twin)
                folds.append((target, max(preset.id, twin)))
                self.lists.presets[index].id = target
            } else {
                self.lists.presets[index].id = twin
            }
        }
    }

    /// The app gives its own presets the same id on every device. When sync is turned on, and both sides have made
    /// something of their own of one and given it another name, they are two presets.
    private static func isAnother(_ preset: FeedPreset, than id: String, in cloud: SyncState, mine: SyncState) -> Bool {
        guard [SyncSeed.alfID, SyncSeed.currentID].contains(id), !mine.hasPreset(id),
              let entry = cloud.presets[id], entry.presence.isPresent, !SyncSeed.isUntouched(preset) else { return false }
        let isTheirsUntouched = cloud.lists(keeping: SyncLists(presets: [], favorites: [])).presets
            .contains { $0.id == id && SyncSeed.isUntouched($0) }
        return !isTheirsUntouched && SyncState.comparable(entry.name.value) != SyncState.comparable(preset.name)
    }

    /// Lists from iCloud with the ids that their presets have after the folds
    func renamed(_ cloud: SyncLists) -> SyncLists {
        let targets = Dictionary(folds.map { ($0.other, $0.target) }, uniquingKeysWith: { first, _ in first })
        var result = cloud
        for index in result.presets.indices {
            if let target = targets[result.presets[index].id] { result.presets[index].id = target }
        }
        return result
    }
}
