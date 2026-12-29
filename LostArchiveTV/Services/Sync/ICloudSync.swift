//
//  ICloudSync.swift
//  LostArchiveTV
//
//  Carries out what the sync core says: on the lists of the app, on the memory of sync and in iCloud.
//  The order of the saves matters, see docs/icloud_sync.md. Turning on is in ICloudSync+Start.
//

import Foundation
import OSLog
import UIKit

/// Keeps the presets and favorites of this device the same as those on the user's other devices.
///
/// While sync is off, this reads one small file at launch and does nothing else. The store in iCloud is not even opened.
@MainActor
final class ICloudSync: ObservableObject {
    enum Status: Equatable {
        case off, on
        /// Another library of the user has turned up, and the user has to say what to keep
        case choose
        /// Another device has removed a lot, and the user has to confirm it
        case held
        case noRoom
        /// This build may not use iCloud
        case unavailable
        case paused(SyncPause)
    }

    /// What the user is asked, or told, before anything changes.
    enum Offer {
        case looking
        case nothingFound
        case ask(SyncPreview)
        case failed(Failure)
    }

    enum Failure: Error, Equatable {
        case needsNewerApp, unavailable, noRoom, noCopy, notSaved
    }

    /// Another device that syncs with this one
    struct Other: Equatable, Identifiable {
        var kind: String
        var written: Date
        var id: String { kind }
    }

    /// How long to wait, in seconds. Tests use shorter times.
    struct Timing: Sendable {
        /// After a change by the user, or a notice from iCloud, more often follows
        var quiet = 2.0
        /// Notices that keep coming don't hold a cycle back for longer than this
        var longestQuiet = 10.0
        /// Between two writes. iCloud slows down apps that write all the time.
        var writeGap = 10.0
        /// Turning on looks for this long when nothing or not everything is there
        var look = 15.0
        /// Without a notice for this long, what is there while turning on counts as all
        var lookQuiet = 1.0
        /// For the missing parts of another library
        var foreign = 60.0
        /// After the app has come to the front, so that its first video comes first
        var activation = 1.0
    }

    /// Nil while tests run
    static let shared: ICloudSync? = AppRuntime.isRunningTests ? nil : makeShared()

    @Published var status = Status.off
    @Published var offer: Offer?
    /// The user has answered, but something had changed since the numbers were shown
    @Published var hasNewNumbers = false
    @Published private(set) var hold: SyncHold?
    @Published private(set) var others: [Other] = []
    /// What has just happened, for the screen of sync
    @Published var notice: String?
    @Published private(set) var copies: [SyncCopy] = []

    let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "ICloudSync")
    let files: SyncFiles
    let preferences: HomeFeedPreferences
    private let presets: PresetManager
    private let favorites: FavoritesManager
    private let makeCloud: () -> CloudStore?
    /// Nil while sync is off
    private(set) var cloud: CloudStore?
    let vendor: () -> String?
    let kind: String
    let prefix: String
    let timing: Timing
    let now: () -> Date
    private let isProtectedDataAvailable: () -> Bool

    /// The same as what is saved, except after a save that failed
    private(set) var memory: SyncMemory?
    private var isMemorySaved = true
    private var isMemoryRead = false

    /// Whether this launch has had a cycle
    var hasCycled = false
    private var hasRoom = true
    private var isOverQuota = false
    private let pageCache = SyncPageCache()
    private var lastWrite: ContinuousClock.Instant?
    /// When parts of another library were first seen in this launch
    private var foreignSince: ContinuousClock.Instant?
    private var foreignWaitLeft: Double? { foreignSince.map { timing.foreign - (ContinuousClock.now - $0) / .seconds(1) } }
    /// The sets that `offer` is about while sync is on
    private var offeredSets: [DeviceSet] = []

    private var editTask: Task<Void, Never>?
    private var wake: (task: Task<Void, Never>, at: ContinuousClock.Instant)?
    private var arrived: (keys: Set<String>, isInitial: Bool, since: ContinuousClock.Instant, task: Task<Void, Never>?)?
    // For ICloudSync+Start
    var looking: Task<Void, Never>?
    var lastNotice = ContinuousClock.now
    var sawInitialDownload = false

    /// - Parameters:
    ///   - cloud: Makes the store. Only called when sync is on or being turned on.
    ///   - vendor: The system's id for this device. Nil before it was unlocked for the first time.
    init(cloud: @escaping () -> CloudStore?, files: SyncFiles, preferences: HomeFeedPreferences, presets: PresetManager,
         favorites: FavoritesManager, vendor: @escaping () -> String?, kind: String, prefix: String = SyncKey.prefix,
         timing: Timing = Timing(), now: @escaping () -> Date = Date.init,
         isProtectedDataAvailable: @escaping () -> Bool = { true }) {
        makeCloud = cloud
        self.files = files
        self.preferences = preferences
        self.presets = presets
        self.favorites = favorites
        self.vendor = vendor
        self.kind = kind
        self.prefix = prefix
        self.timing = timing
        self.now = now
        self.isProtectedDataAvailable = isProtectedDataAvailable

        preferences.onUserRemoval = { [weak self] in self?.noteRemovals($0) }
        preferences.onUserChange = { [weak self] in self?.noteChange() }
        favorites.onUserRemoval = { [weak self] in self?.noteRemovals($0) }
        favorites.onUserChange = { [weak self] in self?.noteChange() }
        readMemory()
    }

    private static func makeShared() -> ICloudSync {
        var folder = "iCloudSync"
        var cloud: () -> CloudStore? = { KeyValueCloudStore() }
        #if DEBUG
        if let stand = FolderCloudStore.folder(in: ProcessInfo.processInfo.arguments) {
            // With a memory of its own: what it knows is not true for iCloud
            folder += "-stand-in"
            cloud = { FolderCloudStore(folder: stand) }
        }
        #endif
        return ICloudSync(
            cloud: cloud,
            files: SyncFiles(folder: URL.applicationSupportDirectory.appendingPathComponent(folder, isDirectory: true)),
            preferences: .shared, presets: .shared, favorites: .shared,
            vendor: { UIDevice.current.identifierForVendor?.uuidString },
            kind: UIDevice.current.model,
            isProtectedDataAvailable: { UIApplication.shared.isProtectedDataAvailable }
        )
    }

    // MARK: - What the screens ask

    var isOn: Bool { memory?.isOn == true }

    /// On, and not stopped by anything that has to do with the account
    var isActive: Bool { isOn && memory?.pause == nil }

    /// Whether there is something that only the user can do
    var needsAttention: Bool {
        switch status {
        case .off, .on: return false
        case .choose, .held, .noRoom, .unavailable: return true
        // It usually ends by itself
        case .paused(.waiting): return memory?.waitingSince.map { now().timeIntervalSince($0) > 24 * 60 * 60 } ?? false
        case .paused: return true
        }
    }

    var lists: SyncLists { SyncLists(presets: preferences.getAllPresets(), favorites: favorites.storedFavorites) }

    func loadCopies() { copies = files.copies() }

    // MARK: - What happens in the app

    func sceneIsActive() {
        guard readMemory(), isOn else { return }
        // Opened before the first cycle, so that a changed account is told before anything is written
        connect()?.synchronize()
        wakeUp(after: timing.activation)
    }

    /// The last changes leave at once: the app may not run again for a long time.
    func sceneIsLeaving() {
        guard isOn else { return }
        cycle(.leaving)
    }

    /// The user has deleted something. This is the only way in which a deletion gets to other devices.
    func noteRemovals(_ removals: [SyncRemoval]) {
        guard isOn, var new = memory else { return }
        removals.forEach { new.note($0) }
        save(new, evenInMemoryOnly: true)
    }

    func noteChange() {
        guard isOn else { return }
        editTask?.cancel()
        editTask = after(timing.quiet) { $0.cycle(.timer) }
    }

    func syncNow() {
        if memory?.pause == .unexplainedLoss, var new = memory {
            new.pause = nil
            save(new)
            status = .on
        }
        cloud?.synchronize()
        cycle(.user)
    }

    // MARK: - Off, and back

    /// The lists, the pages in iCloud and the copies all stay.
    func turnOff() {
        looking?.cancel()
        // Pages that are not complete would make every device that turns sync on wait for the rest
        if isActive, let memory, !memory.hasPublished, let cloud, reading(cloud).sets[memory.device]?.isComplete != true {
            write(memory.pages(besides: reading(cloud), kind: kind, now: now()), of: memory, isUrgent: true)
        }
        // A file that can't be read is replaced here, after the user has said so
        var new = memory ?? SyncMemory(isOn: false, device: SyncKey.newDevice(), state: SyncState(), libraries: [])
        new.turnOff()
        new.waitingSince = nil
        guard save(new) else {
            notice = SyncTexts.failure(.notSaved, kind: kind)
            return
        }
        becomeOff()
        notice = SyncTexts.turnedOff(kind: kind)
    }

    private func becomeOff() {
        editTask?.cancel()
        wake?.task.cancel()
        arrived?.task?.cancel()
        (wake, arrived) = (nil, nil)
        disconnect()
        status = .off
        offer = nil
        hold = nil
        others = []
        foreignSince = nil
        isOverQuota = false
        hasRoom = true
    }

    /// Puts the lists of a copy in the place of the present ones, and turns sync off, so nothing changes elsewhere.
    func putBack(_ copy: SyncCopy) throws {
        try keepCopy(.choice, reason: SyncTexts.Reason.puttingBack)
        if isOn || status != .off { turnOff() }
        guard !isOn, status == .off else { throw Failure.notSaved }
        preferences.replaceStoredData(copy.presets)
        presets.reload()
        favorites.replaceStoredData(copy.favorites)
        notice = "The copy was put back. iCloud Sync is off."
    }

    func delete(_ copy: SyncCopy) {
        files.delete(copy)
        loadCopies()
    }

    // MARK: - The cycle

    /// Brings the lists, the memory and iCloud together. It can be stopped after any step and done again.
    func cycle(_ trigger: SyncTrigger, answer: SyncHoldAnswer? = nil) {
        // Before the first unlock nothing can be read, and what can't be read is not empty
        guard isProtectedDataAvailable(), let vendor = vendor(), readMemory(), let memory, memory.isOn else { return }
        guard let cloud = connect() else {
            status = .unavailable
            return
        }
        let reading = reading(cloud)
        let lists = self.lists
        if trigger.mayFindRoom { isOverQuota = false }

        let step = SyncCycle.run(
            memory: memory, lists: lists, reading: reading, vendor: vendor, kind: kind, prefix: prefix,
            trigger: trigger.first(ofLaunch: !hasCycled),
            foreignWaitIsOver: foreignWaitLeft.map { $0 <= 0 } ?? false,
            alfWasDeleted: preferences.alfWasDeleted, now: now(), answer: answer, newDevice: SyncKey.newDevice
        )
        hasCycled = true
        showOthers(in: reading, of: memory)

        switch step {
        case .nothing:
            break
        case .turnOff:
            logger.info("Turned off, because the copy in iCloud was deleted")
            var new = memory
            new.turnOff()
            guard save(new) else { return }
            becomeOff()
            notice = "The copy in iCloud was deleted on another device. iCloud Sync is off, and everything is still here."
        case .stop(let pause, var new):
            logger.info("Paused: \(pause.rawValue)")
            new.waitingSince = pause == .waiting ? new.waitingSince ?? now() : nil
            save(new, evenInMemoryOnly: true)
            hold = nil
            // What the last cycle said is not known any more
            notice = nil
            // A question about another library can wait. While turning on again, the user is looking at the offer.
            if case .on = status { offer = nil }
            if case .choose = status { offer = nil }
            status = .paused(pause)
        case .hold(let hold, let new):
            logger.info("Holds back \(hold.removes.removals.count) removals")
            save(new)
            self.hold = hold
            offer = nil
            notice = nil
            status = .held
        case .apply(let new, let newMemory, let removes, let pages, let question):
            apply(new, instead: lists, memory: newMemory, changes: removes, pages: pages, question: question,
                  reading: reading, isUrgent: trigger.isLeaving || answer != nil, answer: answer)
        }
    }

    private func apply(_ new: SyncLists, instead old: SyncLists, memory newMemory: SyncMemory, changes: SyncChanges,
                       pages: [Int: SyncPage], question: SyncDecision?, reading: CloudReading, isUrgent: Bool, answer: SyncHoldAnswer?) {
        var newMemory = newMemory
        newMemory.waitingSince = nil
        var copy: Copy?
        if answer == .remove {
            copy = Copy(kind: .choice, reason: SyncTexts.Reason.removal)
        } else if changes.removesSomething || !changes.presetsJoined.isEmpty {
            let today = now().formatted(.iso8601.year().month().day())
            // Small removals come all the time, so the copy of the day is enough for them
            if !changes.presetsRemoved.isEmpty || !changes.presetsJoined.isEmpty || changes.removals.count >= 10 || newMemory.lastCopyDay != today {
                copy = Copy(kind: .routine, reason: changes.removesSomething ? SyncTexts.Reason.removal : SyncTexts.Reason.joining)
                newMemory.lastCopyDay = today
            }
        }
        do {
            try carryOut(new, instead: old, memory: newMemory, copy: copy)
        } catch {
            logger.error("Nothing was changed: \(String(describing: error))")
            hold = nil
            status = .paused(.copyMissing)
            return
        }
        // What was said before no longer fits the numbers next to it
        if answer == .keep, let hold {
            notice = SyncTexts.kept(hold)
        } else if !changes.isEmpty {
            notice = SyncTexts.done(changes)
        }
        hold = nil
        looking?.cancel()
        offer = nil
        delete(newMemory.outdated(in: reading))
        write(pages, of: newMemory, isUrgent: isUrgent)

        let foreign = reading.foreign(Set(newMemory.libraries))
        switch question {
        case .same(let outcome), .takeCloud(let outcome):
            do {
                try adopt(outcome, sets: foreign, choice: nil)
            } catch Failure.noRoom {
                hasRoom = false
            } catch {
                logger.error("Nothing was joined: \(String(describing: error))")
                status = .paused(.copyMissing)
                return
            }
        case .ask(let preview):
            offeredSets = foreign
            offer = .ask(preview)
        case nil, .nothingFound, .needsNewerApp:
            // Parts of it are missing. They get some time before the user is asked about what is there.
            if foreign.isEmpty {
                foreignSince = nil
            } else {
                foreignSince = foreignSince ?? .now
                if let left = foreignWaitLeft, left > 0 { wakeUp(after: left) }
            }
        }
        showStatus()
    }

    /// An answer about another library, while sync is on.
    private func adopt(_ outcome: SyncOutcome, sets: [DeviceSet], choice: SyncChoice?) throws {
        guard var new = memory, let cloud else { return }
        new.adopt(outcome, joining: sets, now: now())
        let pages = new.pages(besides: reading(cloud), kind: kind, now: now())
        guard fits(pages, of: new) else { throw Failure.noRoom }
        if choice == .useDevice { try keepCopy(of: sets) }
        try carryOut(outcome.lists, instead: lists, memory: new,
                     copy: Copy(kind: .choice, reason: SyncTexts.Reason.before(choice, kind: kind)))
        offer = nil
        foreignSince = nil
        write(pages, of: new, isUrgent: true)
        notice = SyncTexts.done(choice, outcome, kind: kind)
        // The devices of that library are known from now on
        showOthers(in: reading(cloud), of: new)
    }

    /// The user has answered the question about another library.
    func answerForeign(_ choice: SyncChoice, basis: Data) {
        // First everything that was on its way in the own library, so that no deletion made there is undone
        cycle(.user)
        guard case .ask(let preview) = offer else { return }
        guard preview.basis == basis, let outcome = preview.outcomes[choice] else {
            hasNewNumbers = true
            return
        }
        hasNewNumbers = false
        do {
            try adopt(outcome, sets: offeredSets, choice: choice)
            showStatus()
        } catch {
            // The next cycle asks again
            logger.error("The answer was not carried out: \(String(describing: error))")
            offer = .failed(error as? Failure ?? .notSaved)
        }
    }

    func answerHold(remove: Bool) {
        guard let shown = hold else { return }
        // More may have arrived since the user read the numbers
        cycle(.user)
        guard hold == shown else { return }
        cycle(.user, answer: remove ? .remove : .keep)
    }

    func showStatus() {
        if case .paused = status, memory?.pause != nil { return }
        if case .ask = offer {
            status = .choose
        } else {
            status = hasRoom && !isOverQuota ? .on : .noRoom
        }
    }

    func showOthers(in reading: CloudReading, of memory: SyncMemory) {
        let own = Set(memory.retired + [memory.device])
        let sets = reading.mine(Set(memory.libraries)).filter { !own.contains($0.device) }
        others = Dictionary(grouping: sets, by: \.kind)
            .compactMap { kind, sets in sets.compactMap(\.written).max().map { Other(kind: kind, written: $0) } }
            .sorted { $0.written > $1.written }
    }

    // MARK: - Saving

    struct Copy {
        var kind: SyncCopyKind
        var reason: String
    }

    /// Saves new lists and what sync knows then, in the order that makes it harmless to be stopped anywhere.
    private func carryOut(_ new: SyncLists, instead old: SyncLists, memory newMemory: SyncMemory, copy: Copy?) throws {
        guard let before = memory, !new.sameStored(as: old) else {
            guard save(newMemory) else { throw Failure.notSaved }
            return
        }
        // Before anything says what is coming: without a copy it must not come
        if let copy { try keepCopy(copy.kind, reason: copy.reason) }
        guard save(before.expecting(newMemory)) else { throw Failure.notSaved }
        do {
            try saveLists(new, state: newMemory.state)
            guard save(newMemory) else { throw Failure.notSaved }
        } catch {
            // The user is told that nothing was changed
            try? saveLists(old, state: before.state)
            save(before, evenInMemoryOnly: true)
            throw error
        }
    }

    func saveLists(_ new: SyncLists, state: SyncState) throws {
        // Another device has or had it, so Settings must not add it again
        if state.presets[SyncSeed.alfID] != nil { preferences.noteALFPresetIsKnown() }
        if !new.samePresetsStored(as: lists) {
            guard preferences.replacePresets(new.presets) else { throw Failure.notSaved }
            presets.reload()
        }
        guard favorites.apply(new.favorites) else { throw Failure.notSaved }
    }

    /// The lists of this device, byte for byte. When this throws, nothing may be changed.
    func keepCopy(_ kind: SyncCopyKind, reason: String) throws {
        do {
            try files.keepCopy(presets: preferences.storedPresets, favorites: favorites.storedData,
                               useDefault: preferences.shouldUseDefaultCollections(), kind: kind, reason: reason, now: now())
        } catch {
            logger.error("No copy could be kept: \(error.localizedDescription)")
            throw Failure.noCopy
        }
        // The screen lists them, and this one may be what the user is looking for
        loadCopies()
    }

    /// What iCloud had, before the lists of this device take its place.
    func keepCopy(of sets: [DeviceSet]) throws {
        // With the texts and the playing preset of this device, for when it is put back
        let lists = sets.state.lists(keeping: self.lists)
        do {
            try files.keepCopy(presets: JSONEncoder().encode(lists.presets), favorites: JSONEncoder().encode(lists.favorites),
                               useDefault: nil, kind: .choice, reason: SyncTexts.Reason.cloud(kind: kind), now: now())
        } catch {
            logger.error("No copy of iCloud could be kept: \(error.localizedDescription)")
            throw Failure.noCopy
        }
        loadCopies()
    }

    /// - Parameter evenInMemoryOnly: For what must count even when the file can't be written: a deletion of the user, or a pause.
    ///   It is then written with the next save.
    /// - Returns: False when the file could not be written. Otherwise what was known before stays.
    @discardableResult
    func save(_ new: SyncMemory, evenInMemoryOnly: Bool = false) -> Bool {
        guard new != memory || !isMemorySaved else { return true }
        do {
            try files.save(new)
        } catch {
            logger.error("The memory could not be saved: \(error.localizedDescription)")
            if evenInMemoryOnly {
                memory = new
                isMemorySaved = false
            }
            return false
        }
        memory = new
        isMemorySaved = true
        isMemoryRead = true
        return true
    }

    /// - Returns: False when nothing is known about sync yet
    @discardableResult
    private func readMemory() -> Bool {
        if isMemoryRead { return true }
        guard isProtectedDataAvailable() else { return false }
        switch files.loadMemory() {
        case .success(let memory):
            self.memory = memory
            isMemoryRead = true
            status = memory?.isOn == true ? memory?.pause.map(Status.paused) ?? .on : .off
            return true
        case .failure(let error):
            logger.error("The memory could not be read: \(error.localizedDescription)")
            status = .paused(.memoryUnreadable)
            return false
        }
    }

    // MARK: - iCloud

    /// Opens the store. Nil when this build may not use it.
    func connect() -> CloudStore? {
        if let cloud { return cloud }
        guard let new = makeCloud() else { return nil }
        new.onChange = { [weak self] in self?.cloudDidChange($0) }
        guard new.synchronize() else {
            logger.error("iCloud is not available to this app")
            return nil
        }
        cloud = new
        return new
    }

    func disconnect() {
        cloud?.onChange = nil
        cloud = nil
    }

    func reading(_ cloud: CloudStore) -> CloudReading {
        CloudReading(values: cloud.values(), prefix: prefix, cache: pageCache)
    }

    private func encoded(_ pages: [Int: SyncPage], of memory: SyncMemory) throws -> [String: Data] {
        try pages.reduce(into: [:]) { $0[SyncKey.page($1.key, of: memory.device, prefix: prefix)] = try SyncPageCoder.data($1.value) }
    }

    func fits(_ pages: [Int: SyncPage], of memory: SyncMemory, without outdated: [DeviceSet] = []) -> Bool {
        guard let cloud, let values = try? encoded(pages, of: memory) else { return false }
        return reading(cloud).hasRoom(for: values, without: outdated)
    }

    /// Removes old sets of this device, see `SyncMemory.outdated`.
    private func delete(_ sets: [DeviceSet]) {
        guard let cloud, !sets.isEmpty else { return }
        for key in sets.flatMap({ $0.keys(prefix: prefix) }) { cloud.set(nil, forKey: key) }
        cloud.synchronize()
        logger.info("Deleted \(sets.count) old sets of this device")
    }

    /// Writes pages of this device and reads them back. Nothing says so when iCloud doesn't take a value.
    ///
    /// - Parameters:
    ///   - isUrgent: Doesn't wait until some time has passed since the last write
    ///   - outdated: Sets to delete once the pages are there
    func write(_ pages: [Int: SyncPage], of memory: SyncMemory, isUrgent: Bool, replacing outdated: [DeviceSet] = []) {
        guard let cloud else { return }
        guard !pages.isEmpty else {
            hasRoom = true
            return
        }
        if !isUrgent, let lastWrite {
            let rest = timing.writeGap - (ContinuousClock.now - lastWrite) / .seconds(1)
            guard rest <= 0 else { return wakeUp(after: rest) }
        }
        guard let values = try? encoded(pages, of: memory), reading(cloud).hasRoom(for: values, without: outdated) else {
            logger.error("No room in iCloud for \(pages.count) pages")
            hasRoom = false
            return
        }
        for (key, value) in values { cloud.set(value, forKey: key) }
        lastWrite = .now
        cloud.synchronize()
        let present = cloud.values()
        hasRoom = values.allSatisfy { present[$0.key] == $0.value }
        if hasRoom { delete(outdated) }
        logger.info("Wrote \(values.count) pages with \(values.values.reduce(0) { $0 + $1.count }) bytes, kept: \(self.hasRoom)")
    }

    private func cloudDidChange(_ change: CloudChange) {
        lastNotice = .now
        switch change {
        case .arrived(let keys):
            logger.info("\(keys.count) values arrived")
            // Another device may have made room
            deliver(keys: keys, isInitial: false)
            lookAgainIfWaiting()
        case .initialDownload:
            logger.info("The first download has arrived")
            sawInitialDownload = true
            deliver(keys: [], isInitial: true)
            lookAgainIfWaiting()
        case .quota:
            logger.error("iCloud has no room")
            isOverQuota = true
            if isActive { showStatus() }
        case .account:
            logger.info("The iCloud account has changed")
            guard isOn, var new = memory else { return }
            // Nothing is written until it is clear whose account this is
            new.pause = .account
            new.waitingSince = nil
            save(new, evenInMemoryOnly: true)
            arrived?.task?.cancel()
            arrived = nil
            hold = nil
            offer = nil
            notice = nil
            status = .paused(.account)
        }
    }

    /// Collects notices, because one change often comes in several.
    private func deliver(keys: [String], isInitial: Bool) {
        guard isOn else { return }
        var waiting = arrived ?? (keys: [], isInitial: false, since: .now, task: nil)
        waiting.task?.cancel()
        waiting.keys.formUnion(keys)
        waiting.isInitial = waiting.isInitial || isInitial
        let waited = (ContinuousClock.now - waiting.since) / .seconds(1)
        waiting.task = after(min(timing.quiet, max(0, timing.longestQuiet - waited))) { sync in
            guard let arrived = sync.arrived else { return }
            sync.arrived = nil
            if arrived.isInitial { sync.cycle(.initialDownload) }
            if !arrived.keys.isEmpty { sync.cycle(.notice(keys: arrived.keys.sorted())) }
        }
        arrived = waiting
    }

    // MARK: - Timers

    /// A cycle at that time, unless there is one before it.
    private func wakeUp(after seconds: Double) {
        let time = ContinuousClock.now + .seconds(seconds)
        if let wake {
            guard time < wake.at else { return }
            wake.task.cancel()
        }
        wake = (after(seconds) { sync in
            sync.wake = nil
            sync.cycle(.timer)
        }, time)
    }

    private func after(_ seconds: Double, _ body: @escaping @MainActor (ICloudSync) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            body(self)
        }
    }
}

private extension SyncTrigger {
    var isLeaving: Bool {
        if case .leaving = self { return true }
        return false
    }

    /// Whether what did not fit before may fit now
    var mayFindRoom: Bool {
        switch self {
        case .launch, .user, .notice, .initialDownload, .checkAccount: return true
        case .timer, .leaving: return false
        }
    }

    /// In the first cycle of a launch, the pages that are read were really kept.
    func first(ofLaunch isFirst: Bool) -> SyncTrigger {
        guard isFirst else { return self }
        switch self {
        case .timer, .user, .leaving: return .launch
        case .launch, .notice, .initialDownload, .checkAccount: return self
        }
    }
}
