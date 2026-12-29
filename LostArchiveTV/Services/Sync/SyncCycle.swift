//
//  SyncCycle.swift
//  LostArchiveTV
//
//  Everything that happens while sync is on. `run` is told what is saved and what iCloud holds, and says what to do.
//  It can be stopped after any step and done again. See docs/icloud_sync.md.
//

import Foundation

/// Watches how much arrives as removed within a day, however many pieces it comes in.
struct SyncWindow: Codable, Equatable {
    var since: Date
    // How much there was at that time
    var presets: Int
    var favorites: Int
    /// By the id of the preset
    var videos: [String: Int]
    /// What other devices removed here since then
    var removed: [SyncRemoval]

    init(lists: SyncLists, now: Date) {
        since = now
        presets = lists.presets.count
        favorites = lists.favorites.count
        videos = Dictionary(lists.presets.map { ($0.id, $0.savedIdentifiers.count) }, uniquingKeysWith: max)
        removed = []
    }

    /// A preset that goes on under another id keeps its number.
    mutating func follow(_ joins: [String: String]) {
        for (old, target) in joins where videos[target] == nil { videos[target] = videos[old] }
    }

    /// Some can be in here already: a cycle that was stopped is done again.
    mutating func add(_ removals: [SyncRemoval]) {
        let known = Set(removed)
        removed += removals.filter { !known.contains($0) }
    }
}

enum SyncPause: String, Codable {
    /// Nothing of the own library is visible. It ends by itself.
    case waiting
    /// The system said that the iCloud account changed
    case account
    /// Something would have gone without a mark, so there is a fault in the app
    case unexplainedLoss
    // The next three are never stored
    case copyMissing, needsNewerApp, memoryUnreadable
}

/// What a device remembers about sync between launches.
struct SyncMemory: Codable, Equatable {
    static let currentFormat = 1

    var format = SyncMemory.currentFormat
    var isOn: Bool
    /// New each time sync is turned on, so that old marks and pages can't touch what the user has just decided
    var device: DeviceID
    /// The system's id for this device when `device` was made
    var vendor: String?
    /// What was known when the lists were last saved, and the user's removals since then
    var state: SyncState
    /// What a cycle is about to save. Set before the lists are saved, and nil again after them.
    var incoming: SyncState?
    var libraries: [String]
    /// All own pages were seen again after they were written
    var hasPublished = false
    var resetSeen: String?
    var pause: SyncPause?
    /// Since when it is paused with `.waiting`. Only for what the user is told.
    var waitingSince: Date?
    var window: SyncWindow?
    /// Ids that this installation used before
    var retired: [DeviceID] = []
    /// Those of them under which there may be newer pages than this device has read. They are never deleted.
    var unread: [DeviceID] = []
    /// The last day on which a copy was made because of small removals
    var lastCopyDay: String?
    /// The names of the presets when sync was last turned off, by id. A name that is still the same was not changed here.
    var namesWhenOff: [String: String]?
}

extension SyncMemory {
    /// Sync is on, with a result that was applied.
    init(turningOn outcome: SyncOutcome, after earlier: SyncMemory?, device: DeviceID, vendor: String?,
         joining sets: [DeviceSet], reset: String?, now: Date) {
        self.init(isOn: true, device: device, vendor: vendor, state: outcome.state, incoming: nil,
                  libraries: sets.libraries.union([UUID().uuidString]).sorted(),
                  resetSeen: reset, window: SyncWindow(lists: outcome.lists, now: now),
                  retired: earlier?.retired ?? [], unread: earlier?.unread ?? [], lastCopyDay: earlier?.lastCopyDay)
        if let old = earlier?.device, old != device, !retired.contains(old) { retired.append(old) }
    }

    /// An answer about a library that turned up while sync was on.
    mutating func adopt(_ outcome: SyncOutcome, joining sets: [DeviceSet], now: Date) {
        state = outcome.state
        incoming = nil
        libraries = sets.libraries.union(libraries).sorted()
        window = SyncWindow(lists: outcome.lists, now: now)
    }

    /// What to save before the lists of `next` are saved. After a kill, `next` is then carried out:
    /// what it brings is no edit of the user, its answer is not asked for again, and its removals are counted.
    func expecting(_ next: SyncMemory) -> SyncMemory {
        var memory = self
        memory.incoming = next.state
        memory.libraries = next.libraries
        memory.window = next.window
        return memory
    }

    /// The lists, the pages in iCloud and the copies all stay.
    mutating func turnOff() {
        if !retired.contains(device) { retired.append(device) }
        if isOn { namesWhenOff = state.presets.filter { $0.value.presence.isPresent }.mapValues(\.name.value) }
        isOn = false
        state = SyncState()
        incoming = nil
        libraries = []
        hasPublished = false
        pause = nil
        window = nil
    }

    /// The user has deleted something. Only this makes a device remove things elsewhere.
    mutating func note(_ removal: SyncRemoval) {
        state.remove(removal)
        incoming?.remove(removal)
    }

    /// The pages of this device that iCloud doesn't have yet.
    func pages(besides reading: CloudReading, kind: String, now: Date) -> [Int: SyncPage] {
        let present = reading.sets[device]?.pages ?? [:]
        var pages: [Int: SyncPage] = [:]
        for number in 0..<SyncState.pageCount {
            let page = SyncPage(libraries: libraries, kind: kind, written: now, state: state.page(number))
            if present[number]?.says(theSameAs: page) != true { pages[number] = page }
        }
        return pages
    }

    /// Old sets of this installation that iCloud no longer needs. Each time sync is turned on leaves one behind.
    ///
    /// Only when everything in them is also in the present pages, and those were seen again after they were written.
    func outdated(in reading: CloudReading) -> [DeviceSet] {
        guard hasPublished, let own = reading.sets[device], own.isComplete else { return [] }
        return outdated(in: reading, besides: own.state, libraries: own.libraries)
    }

    /// The same for pages that are about to be written. Only for when there is no room for them otherwise.
    func outdatedByNextPages(in reading: CloudReading) -> [DeviceSet] {
        outdated(in: reading, besides: state, libraries: Set(libraries))
    }

    private func outdated(in reading: CloudReading, besides state: SyncState, libraries: Set<String>) -> [DeviceSet] {
        Set(retired).subtracting(unread + [device]).sorted().compactMap { reading.sets[$0] }.filter { set in
            set.isComplete && set.libraries.isSubset(of: libraries) && state.joined(set.state) == state
        }
    }

    fileprivate mutating func useNewDevice(_ id: DeviceID) {
        if !retired.contains(device) { retired.append(device) }
        unread.append(device)
        device = id
        hasPublished = false
    }
}

/// A large removal that the user has to confirm.
struct SyncHold: Equatable {
    var removes: SyncChanges
    /// What was removed here before the limit was reached
    var already: [SyncRemoval]
    /// The kinds of the devices that removed it
    var from: [String]
}

enum SyncHoldAnswer {
    case remove, keep
}

enum SyncTrigger {
    case launch, user, timer
    case notice(keys: [String])
    case initialDownload, checkAccount, leaving
}

enum SyncStep {
    case nothing
    /// The copy in iCloud was deleted on another device
    case turnOff
    case stop(SyncPause, memory: SyncMemory)
    /// Nothing is applied until the user has answered
    case hold(SyncHold, memory: SyncMemory)
    /// `question` is about a library that this device has not joined
    case apply(lists: SyncLists, memory: SyncMemory, removes: SyncChanges, pages: [Int: SyncPage], question: SyncDecision?)
}

enum SyncCycle {
    static let windowLength: TimeInterval = 24 * 60 * 60

    /// Works out what to do. Changes nothing.
    ///
    /// - Parameters:
    ///   - prefix: Of the keys in iCloud
    ///   - foreignWaitIsOver: Asks about another library even though parts of it are missing
    ///   - answer: The user's answer to the last `.hold`
    static func run(memory: SyncMemory, lists: SyncLists, reading: CloudReading, vendor: String?, kind: String,
                    prefix: String, trigger: SyncTrigger, foreignWaitIsOver: Bool, alfWasDeleted: Bool, now: Date,
                    answer: SyncHoldAnswer? = nil, newDevice: () -> DeviceID) -> SyncStep {
        guard memory.isOn else { return .nothing }
        if let reset = reading.reset, reset != memory.resetSeen { return .turnOff }
        if reading.needsNewerApp { return .stop(.needsNewerApp, memory: memory) }

        var memory = memory
        // A backup that was put onto another device. The first one may still be writing under the old id.
        // This comes before the look at the account, because such a device starts with nothing from iCloud.
        if let vendor, vendor != memory.vendor {
            memory.useNewDevice(newDevice())
            memory.vendor = vendor
            memory.pause = nil
        }

        let mine = reading.mine(Set(memory.libraries))
        if let pause = pause(of: memory, mine: mine, prefix: prefix, trigger: trigger) {
            memory.pause = pause
            return .stop(pause, memory: memory)
        }
        memory.pause = nil

        if reading.sets[memory.device]?.isComplete == true {
            memory.hasPublished = memory.hasPublished || trigger.showsWhatWasSaved
        } else if memory.hasPublished {
            // They were there, so what is missing now may be newer than what this device knows
            memory.useNewDevice(newDevice())
        }
        memory.libraries = mine.libraries.union(memory.libraries).sorted()

        var merged = memory.state.joined(mine.state)
        if let incoming = memory.incoming { merged.join(incoming) }
        var ticker = Ticker(after: merged, now: now, device: memory.device)
        let leftOut = merged.absorb(lists, base: memory.state, incoming: memory.incoming, ticker: &ticker, everything: false,
                                    seeds: .skipKnown)
        var new = merged.lists(keeping: lists)
        // A preset that the app has just made here says nothing, so what another device has made of it is no removal
        var own = lists
        own.presets.removeAll { leftOut.contains($0.id) && SyncSeed.isUntouched($0) && merged.hasPreset($0.id) }

        guard unexplainedLosses(from: own, to: new, state: merged) == 0 else {
            memory.pause = .unexplainedLoss
            return .stop(.unexplainedLoss, memory: memory)
        }

        var window = memory.window ?? SyncWindow(lists: lists, now: now)
        if abs(now.timeIntervalSince(window.since)) > windowLength { window = SyncWindow(lists: lists, now: now) }
        let joins = merged.joins(from: own, to: new)
        var removes = SyncChanges(from: own, to: new, joins: joins)
        switch answer {
        case .keep:
            for removal in removes.removals + window.removed { merged.revive(removal, ticker: &ticker) }
            new = merged.lists(keeping: lists)
            removes = SyncChanges(from: own, to: new, joins: merged.joins(from: own, to: new))
            window = SyncWindow(lists: new, now: now)
        case .remove:
            window = SyncWindow(lists: new, now: now)
        case nil:
            window.follow(joins)
            if isLarge(removes, in: window) {
                memory.window = window
                let waiting = Set(removes.removals)
                let hold = SyncHold(removes: removes, already: window.removed.filter { !waiting.contains($0) }, from: kinds(of: mine, besides: memory.device, that: removes))
                return .hold(hold, memory: memory)
            }
            window.add(removes.removals)
        }
        memory.window = window

        memory.state = merged
        memory.incoming = nil
        let question = question(lists: new, memory: memory, reading: reading, foreignWaitIsOver: foreignWaitIsOver,
                                alfWasDeleted: alfWasDeleted, now: now)
        return .apply(lists: new, memory: memory, removes: removes,
                      pages: memory.pages(besides: reading, kind: kind, now: now), question: question)
    }

    private static func pause(of memory: SyncMemory, mine: [DeviceSet], prefix: String, trigger: SyncTrigger) -> SyncPause? {
        switch memory.pause {
        case .unexplainedLoss:
            return .unexplainedLoss
        case .account:
            switch trigger {
            case .notice(let keys):
                // The server has named something of the own library, so this is its account
                let devices = Set(mine.map(\.device))
                let isBack = keys.contains { SyncKey.parse($0, prefix: prefix).map { devices.contains($0.device) } ?? false }
                return isBack ? nil : .account
            case .checkAccount:
                return mine.isEmpty ? .account : nil
            default:
                return .account
            }
        case .waiting:
            return mine.isEmpty ? .waiting : nil
        case .copyMissing, .needsNewerApp, .memoryUnreadable, nil:
            return memory.hasPublished && mine.isEmpty ? .waiting : nil
        }
    }

    private static func question(lists: SyncLists, memory: SyncMemory, reading: CloudReading, foreignWaitIsOver: Bool,
                                 alfWasDeleted: Bool, now: Date) -> SyncDecision? {
        let foreign = reading.foreign(Set(memory.libraries))
        guard !foreign.isEmpty, foreignWaitIsOver || !SyncStart.isIncomplete(foreign, in: reading) else { return nil }
        return SyncStart.decide(lists: lists, sets: foreign, mine: memory.state, isFirst: false, reading: reading,
                                alfWasDeleted: alfWasDeleted, device: memory.device, now: now)
    }

    /// The devices whose own pages say that something of this was removed
    private static func kinds(of sets: [DeviceSet], besides device: DeviceID, that removes: SyncChanges) -> [String] {
        let kinds = sets.filter { set in
            let state = set.state
            return set.device != device && removes.removals.contains(where: state.isRemoved)
        }.map(\.kind)
        return Set(kinds).sorted()
    }

    /// Items that would go although nothing says that they were removed. This checks the merge, so it shares no code with it.
    static func unexplainedLosses(from old: SyncLists, to new: SyncLists, state: SyncState) -> Int {
        var losses = 0
        let favorites = Set(new.favorites.map(\.identifier))
        for favorite in old.favorites where !favorites.contains(favorite.identifier) {
            if state.favorites[favorite.identifier]?.presence.isRemoved != true { losses += 1 }
        }
        for preset in old.presets {
            let entry = state.presets[preset.id]
            guard let left = new.presets.first(where: { $0.id == preset.id }) else {
                if entry?.presence.isRemoved != true { losses += 1 }
                continue
            }
            let videos = Set(left.savedIdentifiers.map(\.identifier))
            for video in preset.savedIdentifiers where !videos.contains(video.identifier) {
                if entry?.videos[video.identifier]?.presence.isRemoved != true { losses += 1 }
            }
            let collections = Set(left.enabledCollections)
            for collection in preset.enabledCollections where !collections.contains(collection) {
                if entry?.collections[collection]?.isRemoved != true { losses += 1 }
            }
        }
        return losses
    }

    /// Whether this, with what other devices have already removed in the window, takes more than half of something.
    static func isLarge(_ changes: SyncChanges, in window: SyncWindow) -> Bool {
        guard changes.removesSomething else { return false }

        var presets = Set<String>()
        var favorites = 0
        var videos: [String: Int] = [:]
        for removal in Set(window.removed + changes.removals) {
            switch removal {
            case .preset(let id): presets.insert(id)
            case .favorite: favorites += 1
            case .video(_, let preset): videos[preset, default: 0] += 1
            // Switching all off and a few on is ordinary editing
            case .collection: break
            }
        }
        for id in presets { videos[id] = nil }
        return (presets.count >= 2 && presets.count * 2 > window.presets)
            || (favorites >= 10 && favorites * 2 > window.favorites)
            || videos.contains { $0.value >= 10 && $0.value * 2 > window.videos[$0.key] ?? 0 }
    }
}

private extension SyncTrigger {
    /// Pages that are read now were really kept, by a launch or by an answer of the server
    var showsWhatWasSaved: Bool {
        switch self {
        case .launch, .notice, .initialDownload: return true
        case .user, .timer, .checkAccount, .leaving: return false
        }
    }
}
