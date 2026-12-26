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
        /// Set once the file is open.
        var opened: ResolvedVideo?
        /// While its first seconds load.
        var primer: AssetPrimer?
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
    }

    /// Rows prepared at the same time. Most of the work is waiting for servers.
    private static let places = 3
    private static let limit = 12
    /// Rows that hold their first seconds. As many as fit on a screen. The others are only opened.
    private static let primedLimit = 8
    /// Rows that load their first seconds, with the slow ones that no longer keep a place. Each has a player.
    private static let mostPrimers = 6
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

    /// The setting that decides where videos start.
    var startsAtBeginning: () -> Bool = { PlaybackPreferences.shared.alwaysStartAtBeginning }

    /// Where a row is in the list. The system announces rows in any order, and people start at the top.
    var place: (String) -> Int? = { _ in nil }

    /// While a video plays, the connection belongs to the queue.
    var isSuspended = false {
        didSet {
            guard isSuspended else { return schedule() }
            for entry in entries.values {
                entry.primer?.stop()
                entry.preparing?.cancel()
            }
            let held = entries.values.compactMap(\.primed)
            SwipeMetrics.event("rows_rest", ["rows": "\(entries.count)", "primed": "\(held.count)",
                                             "held": "\(held.reduce(0) { $0 + $1.bytes } / 1_000_000)", "mem": "\(MemoryGauge.footprintMB)"])
        }
    }

    private let lookUp: PlaybackQueue.Resolver
    private let films: FilmSessions
    private var visible: [ArchiveIdentifier] = []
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
    private var heldBytes: Int64 { entries.values.reduce(0) { $0 + ($1.session?.heldBytes ?? $1.primed?.bytes ?? 0) } }

    // MARK: - Rows

    func rowAppeared(_ identifier: ArchiveIdentifier) {
        visible.append(identifier)
        failed.remove(identifier.identifier)
        schedule()
    }

    func rowDisappeared(_ identifier: ArchiveIdentifier) {
        if let index = visible.firstIndex(where: { $0.identifier == identifier.identifier }) { visible.remove(at: index) }
    }

    /// Forgets everything prepared so far, because it may not be valid any more.
    func clear() {
        for (name, entry) in entries { drop(name, entry.id) }
        busy = []
        failed = []
    }

    /// Prepares the rows on screen again, as far as that is needed.
    func refresh() { schedule() }

    // MARK: - Use

    /// The video of a row that is open already, without a wait. Everything between a tap and the picture counts.
    func take(_ descriptor: FeedDescriptor) -> ResolvedVideo? {
        let name = descriptor.identifier.identifier
        guard !descriptor.isRetry, let entry = entries[name], isValid(entry), var prepared = entry.opened,
              fits(prepared, descriptor) else { return nil }
        entries[name] = nil
        entry.primer?.stop()
        entry.preparing?.cancel()
        prepared.primed = entry.primed
        prepared.primed?.picture = entry.picture
        // With the row's place among its owners
        prepared.session = entry.session
        return prepared
    }

    private func fits(_ prepared: ResolvedVideo, _ descriptor: FeedDescriptor) -> Bool {
        let name = prepared.video.mp4File.name
        return descriptor.chosenFile.map { $0 == name } ?? !descriptor.avoidedFiles.contains(name)
    }

    /// The prepared video when there is one that fits. Otherwise looks it up now.
    func resolve(_ descriptor: FeedDescriptor) async throws -> ResolvedVideo {
        // Taken out for good: an asset serves one slot
        let entry = entries.removeValue(forKey: descriptor.identifier.identifier)
        // The player of the slot goes on with whatever has arrived
        entry?.primer?.stop()
        entry?.preparing?.cancel()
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
            && entry.startsAtBeginning == startsAtBeginning()
    }

    // MARK: - Preparing

    private func schedule() {
        scheduled?.cancel()
        scheduled = Task { [weak self, delay] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.prepareNext()
        }
    }

    private func prepareNext() {
        let conditions = conditions()
        guard !isSuspended, conditions.isGenerous, conditions.isSatisfied else { return }
        for (name, entry) in entries where !isValid(entry) { drop(name, entry.id) }
        for (index, row) in nearestRows.enumerated() where busy.count < Self.places && !failed.contains(row.identifier) {
            guard let entry = entries[row.identifier] else {
                prepare(row, conditions)
                continue
            }
            // Loading was cut short, for example by a video that was played, or the row was further down
            if index < Self.primedLimit, let opened = entry.opened, entry.primed == nil, entry.primer == nil, entry.preparing == nil, !entry.isHopeless,
               primingRows.count < Self.mostPrimers, !busy.contains(entry.id) {
                work(on: row.identifier, entry.id) { await $0.prime(opened, row.identifier, entry.id) }
            }
        }
    }

    /// The rows on screen, from the top. Nobody knows the order they were announced in.
    private var nearestRows: [ArchiveIdentifier] {
        visible.enumerated().map { (row: $1, order: (place($1.identifier) ?? .max, $0)) }.sorted { $0.order < $1.order }.map(\.row)
    }

    private func prepare(_ row: ArchiveIdentifier, _ conditions: NetworkConditions) {
        let name = row.identifier
        let lookup = Task { [lookUp] in try await lookUp(FeedDescriptor(identifier: row)) }
        let entry = Entry(lookup: lookup, conditions: conditions, startsAtBeginning: startsAtBeginning())
        makeRoom()
        entries[name] = entry
        work(on: name, entry.id) {
            guard let resolved = try? await lookup.value else { return }
            if resolved.sources.first?.isStored == true {
                if await $0.openFilm(resolved, name, entry.id) { await $0.prime(resolved, name, entry.id) }
            } else if (try? await resolved.video.asset.load(.tracks, .duration)) != nil {
                await $0.prime(resolved, name, entry.id)
            }
        }
    }

    /// The film of a row whose video is played from the byte store. Its asset is a placeholder that opens nothing.
    ///
    /// - Returns: false when the film cannot be had here. The row is then left to the queue, which knows what to do about it.
    private func openFilm(_ resolved: ResolvedVideo, _ name: String, _ id: UUID) async -> Bool {
        guard entries[name]?.id == id, let source = resolved.sources.first,
              let session = films.session(for: source.film, identifier: resolved.video.identifier, start: resolved.video.startPosition,
                                          statedSeconds: source.file.duration) else { return false }
        session.retain()
        entries[name]?.session = session
        // Reads the index and opens the port, so that a tap need not wait for either
        let isOpen = (try? await session.asset()) != nil
        guard entries[name]?.id == id else { return false }
        return isOpen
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
    private func prime(_ resolved: ResolvedVideo, _ name: String, _ id: UUID) async {
        guard entries[name]?.id == id else { return }
        entries[name]?.opened = resolved
        guard !isSuspended, nearestRows.prefix(Self.primedLimit).contains(where: { $0.identifier == name }) else { return }
        var film: (session: FilmSession, asset: AVURLAsset)?
        if let session = entries[name]?.session {
            if entries[name]?.needsPlayer != true, await primeFilm(session, resolved, name, id) { return }
            // Only a player has the decoder for its picture. It asks for one piece and then waits, so the film is made first.
            guard entries[name]?.id == id, entries[name]?.needsPlayer == true, !isSuspended,
                  let asset = try? await session.reopened(at: resolved.video.startPosition), entries[name]?.id == id else { return }
            film = (session, asset)
        }
        guard !isSuspended, entries.values.filter({ $0.primer != nil }).count < Self.mostPrimers else { return }
        let primer = AssetPrimer(resolved.video, patience: primerPatience, film: film)
        primer.isWanted = { [weak self] in self?.isStillWanted(name) ?? false }
        entries[name]?.primer = primer
        let primed = await primer.run { [weak self] picture in
            guard let self, self.entries[name]?.id == id else { return }
            self.entries[name]?.picture = picture
        }
        guard entries[name]?.id == id else { return }
        entries[name]?.primer = nil
        entries[name]?.primed = primed
        entries[name]?.isHopeless = primer.gaveUp
        // The queue deals with the reason, with a new asset
        guard primer.hasFailed else { return }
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
        conditions().isGenerous && conditions().isSatisfied && visible.contains { $0.identifier == name }
    }

    /// Done, or out of time. A row that is open may go on, but the next one no longer waits for it.
    private func finish(_ name: String, _ id: UUID) {
        if busy.remove(id) != nil, entries[name]?.id == id, entries[name]?.opened == nil {
            failed.insert(name)
            drop(name, id)
        }
        prepareNext()
    }

    private func drop(_ name: String, _ id: UUID) {
        guard let entry = entries[name], entry.id == id else { return }
        entry.lookup.cancel()
        entry.primer?.stop()
        entry.preparing?.cancel()
        entry.session?.release()
        entries[name] = nil
        busy.remove(id)
    }

    /// Rows on screen are never dropped for others, or both would be prepared over and over.
    private func makeRoom() {
        guard entries.count >= Self.limit else { return }
        let shown = Set(visible.map(\.identifier))
        if let oldest = entries.filter({ !shown.contains($0.key) }).min(by: { $0.value.date < $1.value.date }) {
            drop(oldest.key, oldest.value.id)
        }
    }

    // MARK: - For tests

    var isIdle: Bool { busy.isEmpty }
    /// Rows whose video is open.
    var preparedRows: Set<String> { Set(entries.filter { !busy.contains($0.value.id) }.keys) }
    /// Rows with a player.
    var primingRows: Set<String> { Set(entries.filter { $0.value.primer != nil }.keys) }
    /// Rows whose first seconds are loaded.
    var primedRows: Set<String> { Set(entries.filter { $0.value.primed != nil }.keys) }
}
