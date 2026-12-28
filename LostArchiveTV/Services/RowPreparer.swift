//
//  RowPreparer.swift
//  LostArchiveTV
//

import AVFoundation
import Foundation
import OSLog
import UIKit

/// Looks up the videos of the list rows on screen and loads their first seconds, so that one plays soon after it is tapped.
///
/// Only on a network that is neither metered nor in Low Data Mode, because most of these videos are never played.
/// Each costs a lookup, the index of its file and a few seconds of video, about 5 MB together. The players are gone when
/// that is done, see `AssetPrimer`.
///
/// A video that is played from the byte store has no asset to open. Its row keeps the `FilmSession` instead, as one of its
/// owners, and the film gets its first seconds and its first picture without a player. Whoever takes the row gets the film
/// with it, and the row's place among the owners.
@MainActor
final class RowPreparer {
    private struct Entry {
        let id = UUID()
        let lookup: Task<ResolvedVideo, Error>
        let date = Date()
        // What the result depends on
        let conditions: NetworkConditions
        let startsAtBeginning: Bool
        let isExternal: Bool
        /// Set once it is looked up.
        var found: ResolvedVideo?
        /// While its first seconds load.
        var load: RowLoad?
        /// Its first seconds do not come, so nobody tries again.
        var isHopeless = false
        var primed: PrimedStart?
        var picture: Data?
        /// The film of a video from the byte store. The row is one of its owners until somebody takes it over.
        var session: FilmSession?
        /// While the film gets its first seconds without a player.
        var preparing: Task<PrimedStart, Error>?
        /// Only a player can show the first picture of this film.
        var needsPlayer = false
        /// Somebody waits for its film to open. That can take longer than its place is kept, and must not begin twice.
        var isOpening = false

        /// Milliseconds since somebody began to prepare it.
        var age: Int { Int(Date().timeIntervalSince(date) * 1000) }
        var isLoading: Bool { load != nil || preparing != nil || isOpening }
        /// For the log.
        var stage: String {
            if primed != nil { return "primed" }
            if isLoading { return "loading" }
            return isHopeless ? "hopeless" : found == nil ? "lookup" : "found"
        }

        /// Lets the players go. What has arrived stays in the asset or in the film.
        @MainActor func stop() {
            load?.stop()
            preparing?.cancel()
        }
    }

    /// Rows prepared at the same time: about a screen of them, because any of them can be tapped. The work is waiting for
    /// servers, which give each connection a set speed, so that one after the other takes as many times longer.
    private static let places = 6
    /// The same after the Archive has asked for fewer requests.
    private static let politePlaces = 2
    /// Rows below the last one on screen that are looked up, which is one small request each.
    private static let lookahead = 6
    private static let limit = 24
    /// Rows that hold their first seconds. As many as fit on a screen. The others are only looked up.
    private static let primedLimit = 8
    /// Rows that load their first seconds, with the slow ones that no longer keep a place. Each has a player, or two while
    /// a second server is asked.
    private static let mostLoads = 6
    private static let mostSeconds = 3
    /// Addresses can change, and servers close connections that are not used.
    private static let lifetime: TimeInterval = 10 * 60
    /// Rows that scroll past quickly are left alone.
    var delay = 0.2
    /// A row that takes longer makes room for the others.
    var patience = 8.0
    /// When loading the first seconds of a row ends without them.
    var primerPatience = AssetPrimer.Patience()
    /// The network as the queue sees it.
    var conditions: () -> NetworkConditions = { NetworkConditions() }
    /// AirPlay changes the order of the ways to play a video.
    var isExternal: () -> Bool = { ExternalRoute.shared.hasExternalRoute }

    /// The setting that decides where videos start.
    var startsAtBeginning: () -> Bool = { PlaybackPreferences.shared.alwaysStartAtBeginning }

    /// Where a row is in the list. The system announces rows in any order, and people start at the top.
    var place: (String) -> Int? = { _ in nil }

    /// The rows that follow one in the list.
    var following: (_ name: String, _ count: Int) -> [ArchiveIdentifier] = { _, _ in [] }
    /// Whether the Archive has asked for fewer requests lately.
    var isThrottled: @Sendable () async -> Bool = { await ArchiveThrottle.shared.state != .open }
    /// When another server is asked for the video of a row, in seconds.
    var secondAfter = RowLoad.usualPatience

    /// The row whose video is opened now. The queue takes its players over as they are.
    private var tapped: String?

    /// Call before the queue starts with the video of a row. From then on the connection belongs to it.
    func open(_ name: String) {
        tapped = name
        isSuspended = true
    }

    /// While a video plays, the connection belongs to the queue.
    var isSuspended = false {
        didSet {
            guard isSuspended else {
                tapped.map { entries[$0]?.stop() }
                tapped = nil
                return schedule()
            }
            for (name, entry) in entries where name != tapped { entry.stop() }
            let held = entries.values.compactMap(\.primed)
            SwipeMetrics.event("rows_rest", ["rows": "\(entries.count)", "primed": "\(held.count)",
                                             "held": "\(held.reduce(0) { $0 + $1.bytes } / 1_000_000)", "mem": "\(MemoryGauge.footprintMB)"])
        }
    }

    private let lookUp: PlaybackQueue.Resolver
    private let films: FilmSessions
    /// Learns about the black bars of the videos.
    var shapes = PictureShapes.shared
    private var visible: [ArchiveIdentifier] = []
    /// When a row came onto the screen.
    private var since: [String: Double] = [:]
    private var isPolite = false
    private var entries: [String: Entry] = [:]
    /// The entries being prepared right now.
    private var busy: Set<UUID> = []
    /// Rows that could not be prepared. They get another chance when they appear again.
    private var failed: Set<String> = []
    private var scheduled: Task<Void, Never>?
    private var memoryWarning: NSObjectProtocol?

    /// - Parameter films: where the films of stored videos come from. The queue that plays the rows must use the same.
    init(lookUp: @escaping PlaybackQueue.Resolver, films: FilmSessions? = nil) {
        self.lookUp = lookUp
        self.films = films ?? .shared
        // What the rows hold is video data too, and the queue that plays gets that much less
        MemoryLedger.shared.register(self, held: { [weak self] in self?.heldBytes ?? 0 })
        memoryWarning = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.clear() } }
    }

    deinit {
        scheduled?.cancel()
        if let memoryWarning { NotificationCenter.default.removeObserver(memoryWarning) }
        // No film outlives its rows
        let sessions = entries.values.compactMap(\.session)
        if !sessions.isEmpty { Task { @MainActor in sessions.forEach { $0.release() } } }
    }

    /// What a film holds is in its session, and that grows after the first seconds.
    private var heldBytes: Int64 {
        entries.values.reduce(0) { $0 + ($1.session?.heldBytes ?? $1.primed?.bytes ?? $1.load?.bytes ?? 0) }
    }
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: - Rows

    func rowAppeared(_ identifier: ArchiveIdentifier) {
        visible.append(identifier)
        since[identifier.identifier] = now
        failed.remove(identifier.identifier)
        schedule()
        lookForBars(identifier.identifier)
    }

    /// As long as the row is on screen. After that it has to come back, or be tapped.
    private func lookForBars(_ name: String) {
        guard let entry = entries[name], let picture = entry.picture, let video = entry.found?.video else { return }
        shapes.note(picture, of: video) { [weak self] in self?.isVisible(name) ?? false }
    }

    func rowDisappeared(_ identifier: ArchiveIdentifier) {
        if let index = visible.firstIndex(where: { $0.identifier == identifier.identifier }) { visible.remove(at: index) }
        guard !isVisible(identifier.identifier) else { return }
        since[identifier.identifier] = nil
        // The rows that came in its place need the connection now
        if !isSuspended, let entry = entries[identifier.identifier], entry.isLoading {
            entry.stop()
            schedule()
        }
    }

    private func isVisible(_ name: String) -> Bool { visible.contains { $0.identifier == name } }

    /// Forgets everything prepared so far, because it may not be valid any more.
    func clear() {
        for (name, entry) in entries { drop(name, entry.id) }
        busy = []
        failed = []
    }

    /// Prepares the rows on screen again, as far as that is needed.
    func refresh() { schedule() }

    // MARK: - Use

    /// The video of a row that is looked up already, without a wait. Everything between a tap and the picture counts.
    func take(_ descriptor: FeedDescriptor) -> ResolvedVideo? {
        let name = descriptor.identifier.identifier
        guard !descriptor.isRetry, let entry = entries[name], isValid(entry), var prepared = entry.found,
              fits(prepared, descriptor) else { return nil }
        logTaken(name, entry)
        // Another server may have been first, just now
        if let load = entry.load { prepared = load.video }
        entries[name] = nil
        // The queue goes on with the players of a file. A film is made in its session, whoever asks for it, so its row
        // hands over that and no player.
        if name == tapped, entry.primed == nil, entry.session == nil {
            prepared.rowLoad = entry.load
            tapped = nil
        } else {
            entry.stop()
        }
        prepared.primed = entry.primed
        prepared.primed?.picture = entry.picture
        // With the row's place among its owners
        prepared.session = entry.session
        return prepared
    }

    /// Takes back what the queue has loaded and nobody has watched, for the rows on screen. They would load the same again as soon as
    /// the player has closed, and the next tap often comes before that is done.
    func takeBack(_ slots: [QueueSlot]) {
        guard conditions().isGenerous else { return }
        // What a film has loaded is in its session, and not in the asset
        func holder(_ slot: QueueSlot) -> ObjectIdentifier? { slot.isStored ? slot.session.map { ObjectIdentifier($0) } : slot.video.map { ObjectIdentifier($0.asset) } }
        let watched = Set(slots.filter(\.isVisited).compactMap(holder))
        for slot in slots where !slot.isVisited && slot.isPrimed && slot.player == nil && slot.holdsData {
            guard let video = slot.video, let time = slot.primedTime, isVisible(slot.identifier), entries[slot.identifier]?.primed == nil,
                  let holder = holder(slot), !watched.contains(holder) else { continue }
            if let old = entries[slot.identifier] { drop(slot.identifier, old.id) }
            let found = ResolvedVideo(video: video, sources: slot.sources.sorted { a, _ in a == slot.source }, stillFrames: slot.stillFrames)
            var entry = Entry(lookup: Task { found }, conditions: conditions(), startsAtBeginning: startsAtBeginning(), isExternal: isExternal())
            entry.found = found
            entry.primed = PrimedStart(time: time, bytes: slot.heldBytes)
            entry.picture = slot.picture
            // The row is one more owner, before the slot lets its film go
            slot.session?.retain()
            entry.session = slot.session
            entries[slot.identifier] = entry
        }
        letGoOfFarRows()
    }

    private func fits(_ prepared: ResolvedVideo, _ descriptor: FeedDescriptor) -> Bool {
        let name = prepared.video.mp4File.name
        return descriptor.chosenFile.map { $0 == name } ?? !descriptor.avoidedFiles.contains(name)
    }

    /// The prepared video when there is one that fits. Otherwise looks it up now.
    func resolve(_ descriptor: FeedDescriptor) async throws -> ResolvedVideo {
        // Taken out for good: an asset serves one slot
        let entry = entries.removeValue(forKey: descriptor.identifier.identifier)
        logTaken(descriptor.identifier.identifier, entry)
        entry?.stop()
        if let entry, !descriptor.isRetry, isValid(entry), var prepared = try? await entry.lookup.value {
            prepared.primed = entry.primed
            prepared.primed?.picture = entry.picture
            if fits(prepared, descriptor), !Task.isCancelled {
                prepared.session = entry.session
                return prepared
            }
        }
        // Nobody takes the film
        entry?.session?.release()
        try Task.checkCancellation()
        return try await lookUp(descriptor)
    }

    private func isValid(_ entry: Entry) -> Bool {
        entry.conditions == conditions() && Date().timeIntervalSince(entry.date) < Self.lifetime
            && entry.startsAtBeginning == startsAtBeginning() && entry.isExternal == isExternal()
    }

    // MARK: - Preparing

    /// Soon, and not later because more rows come: a list that is scrolled slowly would never begin.
    private func schedule() {
        guard scheduled == nil else { return }
        scheduled = Task { [weak self, delay, isThrottled] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            let isPolite = await isThrottled()
            guard let self else { return }
            self.isPolite = isPolite
            self.scheduled = nil
            self.prepareNext()
            if !self.isSuspended, self.visible.contains(where: { !self.isSettled($0.identifier) }) { self.schedule() }
        }
    }

    /// It does not just scroll past.
    private func isSettled(_ name: String) -> Bool { since[name].map { now - $0 >= delay * 0.9 } ?? false }

    private func prepareNext() {
        let conditions = conditions()
        guard !isSuspended, conditions.isGenerous, conditions.isSatisfied else { return }
        for (name, entry) in entries where !isValid(entry) { drop(name, entry.id) }
        let places = isPolite ? Self.politePlaces : Self.places
        // One that has left the screen waits for its answer, and keeps nobody from beginning
        var used: Int { entries.filter { busy.contains($0.value.id) && isVisible($0.key) }.count }
        for (index, row) in nearestRows.enumerated() where used < places && !failed.contains(row.identifier) && isSettled(row.identifier) {
            guard let entry = entries[row.identifier] else {
                prepare(row, conditions)
                continue
            }
            // Only looked up so far, cut short, for example by a video that was played, or the row was further down
            if index < Self.primedLimit, let found = entry.found, entry.primed == nil, !entry.isLoading, !entry.isHopeless,
               loadingRows.count < Self.mostLoads, !busy.contains(entry.id) {
                work(on: row.identifier, entry.id) { await $0.prime(found, row.identifier, entry.id) }
            }
        }
        if !isPolite { lookAhead(conditions) }
    }

    /// The next rows are only looked up, once all on screen are. When they appear, their videos load at once.
    private func lookAhead(_ conditions: NetworkConditions) {
        guard let last = nearestRows.last(where: { place($0.identifier) != nil })?.identifier,
              nearestRows.allSatisfy({ entries[$0.identifier]?.found != nil || failed.contains($0.identifier) }) else { return }
        for row in following(last, Self.lookahead) where entries[row.identifier] == nil && !failed.contains(row.identifier) {
            prepare(row, conditions)
        }
    }

    /// The rows on screen, from the top. Nobody knows the order they were announced in.
    private var nearestRows: [ArchiveIdentifier] {
        visible.enumerated().map { (row: $1, order: (place($1.identifier) ?? .max, $0)) }.sorted { $0.order < $1.order }.map(\.row)
    }

    private func prepare(_ row: ArchiveIdentifier, _ conditions: NetworkConditions) {
        let name = row.identifier
        let lookup = Task { [lookUp] in try await lookUp(FeedDescriptor(identifier: row)) }
        let entry = Entry(lookup: lookup, conditions: conditions, startsAtBeginning: startsAtBeginning(), isExternal: isExternal())
        makeRoom()
        entries[name] = entry
        log("row_begun", name, entry.id)
        work(on: name, entry.id) {
            if let resolved = try? await lookup.value { await $0.prime(resolved, name, entry.id) }
        }
    }

    /// The film of a row whose video is played from the byte store. Its asset is a placeholder that opens nothing.
    ///
    /// - Returns: nil when the film cannot be had here, or when somebody else has the row by now.
    private func openFilm(_ found: ResolvedVideo, _ name: String, _ id: UUID) async -> FilmSession? {
        if let session = entries[name]?.session { return session }
        guard let source = found.sources.first,
              let session = films.session(for: source.film, identifier: found.video.identifier, start: found.video.startPosition,
                                          statedSeconds: source.file.duration) else { return nil }
        session.retain()
        entries[name]?.session = session
        // Reads the index and opens the port, so that a tap need not wait for either
        let isOpen = (try? await session.asset()) != nil
        return isOpen && entries[name]?.id == id ? session : nil
    }

    /// Takes a place until the work is done, or takes too long.
    private func work(on name: String, _ id: UUID, _ work: @escaping @MainActor (RowPreparer) async -> Void) {
        busy.insert(id)
        Task { [weak self] in
            if let self { await work(self) }
            self?.finish(name, id)
        }
        Task { [weak self, patience] in
            try? await Task.sleep(for: .seconds(patience))
            self?.finish(name, id)
        }
    }

    /// The nearest rows get their first seconds too.
    private func prime(_ found: ResolvedVideo, _ name: String, _ id: UUID) async {
        guard entries[name]?.id == id else { return }
        entries[name]?.found = found
        log("row_found", name, id)
        StillFrameLoader.shared.prefetch(Array(found.stillFrames.prefix(1)))
        guard !isSuspended, nearestRows.prefix(Self.primedLimit).contains(where: { $0.identifier == name }) else { return }
        var film: (session: FilmSession, asset: AVURLAsset)?
        if found.sources.first?.isStored == true {
            entries[name]?.isOpening = true
            defer { if entries[name]?.id == id { entries[name]?.isOpening = false } }
            guard let session = await openFilm(found, name, id) else {
                // The queue deals with the reason
                guard entries[name]?.id == id else { return }
                failed.insert(name)
                return drop(name, id)
            }
            guard !isSuspended else { return }
            if entries[name]?.needsPlayer != true, await primeFilm(session, found, name, id) { return }
            // Only a player has the decoder for its picture. It asks for one piece and then waits, so the film is made first.
            guard entries[name]?.id == id, entries[name]?.needsPlayer == true, !isSuspended,
                  let asset = try? await session.reopened(at: found.video.startPosition), entries[name]?.id == id, !isSuspended else { return }
            film = (session, asset)
        }
        guard loadingRows.count < Self.mostLoads else { return }
        let load = RowLoad(found, patience: primerPatience, secondAfter: secondAfter, film: film) { [weak self] picture in
            guard let self, self.entries[name]?.id == id else { return }
            self.entries[name]?.picture = picture
            self.lookForBars(name)
        }
        load.isWanted = { [weak self] in self?.isStillWanted(name) ?? false }
        load.mayAskSecond = { [weak self] in
            guard let self, !self.isPolite else { return false }
            return self.entries.values.filter { $0.load?.second != nil }.count < Self.mostSeconds
        }
        entries[name]?.load = load
        let primed = await load.run()
        guard entries[name]?.id == id else { return }
        entries[name]?.load = nil
        entries[name]?.found = load.video
        entries[name]?.primed = primed
        entries[name]?.isHopeless = primed == nil && load.gaveUp
        log("row_primed", name, id)
        letGoOfFarRows()
        // The queue deals with the reason, with a new asset. So it does with a server that never answered, and the row gets another
        // chance when it appears again.
        guard load.hasFailed || load.gaveUp && !load.first.isOpened else { return }
        failed.insert(name)
        drop(name, id)
    }

    /// The first seconds and the first picture of a film, without a player.
    ///
    /// - Returns: false when the film needs a player for that, which `Entry.needsPlayer` then says.
    private func primeFilm(_ session: FilmSession, _ resolved: ResolvedVideo, _ name: String, _ id: UUID) async -> Bool {
        let preparing = Task { try await session.prepare(from: resolved.video.startPosition) }
        entries[name]?.preparing = preparing
        let result = await preparing.result
        guard entries[name]?.id == id else { return true }
        entries[name]?.preparing = nil
        switch result {
        case .success(let primed):
            entries[name]?.primed = primed
            entries[name]?.picture = primed.picture
            // Before the tap, so that the player has it from the start
            lookForBars(name)
            log("row_primed", name, id)
            letGoOfFarRows()
        case .failure(let error):
            switch FilmFailure(error) {
            // Without a decoder for its picture, or with a picture that could not be decoded here: a player has to say that
            case .needsPlayer, .decodeFailed:
                entries[name]?.needsPlayer = true
                return false
            // The row was taken, or a video began to play. It is tried again when it is wanted again.
            case .interrupted: break
            // The queue deals with the reason, with a film of its own
            default:
                failed.insert(name)
                drop(name, id)
            }
        }
        return true
    }

    /// The network can become a metered one, and the row can leave the screen, also with its whole list.
    private func isStillWanted(_ name: String) -> Bool {
        conditions().isGenerous && conditions().isSatisfied && isVisible(name)
    }

    /// Done, or out of time. A row that was looked up may go on, but the next one no longer waits for it.
    private func finish(_ name: String, _ id: UUID) {
        if busy.remove(id) != nil, entries[name]?.id == id, entries[name]?.found == nil {
            failed.insert(name)
            drop(name, id)
        }
        prepareNext()
    }

    private func drop(_ name: String, _ id: UUID) {
        guard let entry = entries[name], entry.id == id else { return }
        entry.lookup.cancel()
        entry.stop()
        entry.session?.release()
        entries[name] = nil
        busy.remove(id)
    }

    /// Rows on screen are never dropped for others, or both would be prepared over and over.
    private func makeRoom() {
        guard entries.count >= Self.limit else { return }
        dropOldest { _ in true }
    }

    /// First seconds take megabytes, a look-up nearly nothing. So of the rows that have left the screen fewer keep them.
    private func letGoOfFarRows() {
        for _ in 0..<max(0, primedRows.count - Self.primedLimit) { dropOldest { $0.primed != nil } }
    }

    private func dropOldest(where isMeant: (Entry) -> Bool) {
        let shown = Set(visible.map(\.identifier))
        if let oldest = entries.filter({ !shown.contains($0.key) && isMeant($0.value) }).min(by: { $0.value.date < $1.value.date }) {
            drop(oldest.key, oldest.value.id)
        }
    }

    /// Rows with a player. A film gets its first seconds without one.
    private var loadingRows: Set<String> { Set(entries.filter { $0.value.load != nil }.keys) }

    // MARK: - Log

    /// How far a row was, and for how long somebody had been at it. Says why the opening of a video was slow.
    private func log(_ event: String, _ name: String, _ id: UUID) {
        guard let entry = entries[name], entry.id == id else { return }
        SwipeMetrics.event(event, ["id": name, "place": "\(place(name) ?? -1)", "ms": "\(entry.age)", "stage": entry.stage,
                                   "busy": "\(busy.count)", "visible": "\(visible.count)"])
    }

    private func logTaken(_ name: String, _ entry: Entry?) {
        SwipeMetrics.event("row_taken", ["id": name, "stage": entry?.stage ?? "none", "ms": entry.map { "\($0.age)" } ?? "",
                                         "shown": "\(isVisible(name))"])
    }

    // MARK: - For tests

    var isIdle: Bool { busy.isEmpty }
    /// Rows on screen that need no more work.
    var preparedRows: Set<String> { Set(entries.filter { !busy.contains($0.value.id) && isVisible($0.key) }.keys) }
    var primingRows: Set<String> { loadingRows }
    func player(of name: String) -> AVPlayer? { entries[name]?.load?.first.player }
    /// Rows whose first seconds are loaded.
    var primedRows: Set<String> { Set(entries.filter { $0.value.primed != nil }.keys) }
}
