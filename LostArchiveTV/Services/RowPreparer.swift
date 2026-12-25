//
//  RowPreparer.swift
//  LostArchiveTV
//

import AVFoundation
import Foundation
import OSLog
import UIKit

/// Looks up and opens the videos of the list rows on screen, so that most of the work is done when one is tapped.
///
/// Only on a network that is neither metered nor in Low Data Mode, because most of these videos are never played.
/// Each costs a lookup and the index of its file, about 1 MB together. No player is made.
@MainActor
final class RowPreparer {
    private struct Entry {
        let id = UUID()
        let lookup: Task<ResolvedVideo, Error>
        let date = Date()
        // What the result depends on
        let conditions: NetworkConditions
        let startsAtBeginning: Bool
    }

    /// Rows prepared at the same time. Most of the work is waiting for servers.
    private static let places = 3
    private static let limit = 12
    /// Addresses can change, and servers close connections that are not used.
    private static let lifetime: TimeInterval = 10 * 60
    /// Rows that scroll past quickly are left alone.
    var delay = 0.2
    /// A row that takes longer makes room for the others.
    var patience = 8.0
    /// The network as the queue sees it.
    var conditions: () -> NetworkConditions = { NetworkConditions() }

    /// The setting that decides where videos start.
    var startsAtBeginning: () -> Bool = { PlaybackPreferences.shared.alwaysStartAtBeginning }

    /// Where a row is in the list. The system announces rows in any order, and people start at the top.
    var place: (String) -> Int? = { _ in nil }

    /// While a video plays, the connection belongs to the queue.
    var isSuspended = false { didSet { if !isSuspended { schedule() } } }

    private let lookUp: PlaybackQueue.Resolver
    private var visible: [ArchiveIdentifier] = []
    private var entries: [String: Entry] = [:]
    /// The entries being prepared right now.
    private var busy: Set<UUID> = []
    /// Rows that could not be prepared. They get another chance when they appear again.
    private var failed: Set<String> = []
    private var scheduled: Task<Void, Never>?
    private var memoryWarning: NSObjectProtocol?

    init(lookUp: @escaping PlaybackQueue.Resolver) {
        self.lookUp = lookUp
        memoryWarning = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.clear() } }
    }

    deinit {
        scheduled?.cancel()
        if let memoryWarning { NotificationCenter.default.removeObserver(memoryWarning) }
    }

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
        entries.values.forEach { $0.lookup.cancel() }
        entries = [:]
        busy = []
        failed = []
    }

    /// Prepares the rows on screen again, as far as that is needed.
    func refresh() { schedule() }

    // MARK: - Use

    /// The prepared video when there is one that fits. Otherwise looks it up now.
    func resolve(_ descriptor: FeedDescriptor) async throws -> ResolvedVideo {
        // Taken out for good: an asset serves one slot
        if let entry = entries.removeValue(forKey: descriptor.identifier.identifier), !descriptor.isRetry, isValid(entry),
           let prepared = try? await entry.lookup.value {
            let name = prepared.video.mp4File.name
            if descriptor.chosenFile.map({ $0 == name }) ?? !descriptor.avoidedFiles.contains(name) { return prepared }
        }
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
        let missing = visible.filter { entries[$0.identifier] == nil && !failed.contains($0.identifier) }
            .enumerated().map { (row: $1, order: (place($1.identifier) ?? .max, $0)) }
            .sorted { $0.order < $1.order }
        for (row, _) in missing where busy.count < Self.places && entries[row.identifier] == nil { prepare(row, conditions) }
    }

    private func prepare(_ row: ArchiveIdentifier, _ conditions: NetworkConditions) {
        let name = row.identifier
        let lookup = Task { [lookUp] in try await lookUp(FeedDescriptor(identifier: row)) }
        let entry = Entry(lookup: lookup, conditions: conditions, startsAtBeginning: startsAtBeginning())
        makeRoom()
        entries[name] = entry
        busy.insert(entry.id)
        Task { [weak self] in
            var isOpen = false
            if let asset = try? await lookup.value.video.asset {
                isOpen = (try? await asset.load(.tracks, .duration)) != nil
            }
            self?.finish(name, entry.id, isOpen: isOpen)
        }
        Task { [weak self, patience] in
            try? await Task.sleep(for: .seconds(patience))
            self?.finish(name, entry.id, isOpen: false)
        }
    }

    private func finish(_ name: String, _ id: UUID, isOpen: Bool) {
        guard busy.remove(id) != nil else { return }
        if !isOpen {
            failed.insert(name)
            drop(name, id)
        }
        prepareNext()
    }

    private func drop(_ name: String, _ id: UUID) {
        guard let entry = entries[name], entry.id == id else { return }
        entry.lookup.cancel()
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
}
