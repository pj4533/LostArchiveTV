//
//  PlaybackQueue+Probe.swift
//  LostArchiveTV
//
//  A look into the first bytes of a file, for videos whose metadata says too little to choose the way to play them. A film
//  under a name that the player refuses, a large index at the end of the file and a large QuickTime film are recognised by
//  this alone.
//
//  A lookup never waits for it, and ordinary videos must not be slower for it: the look costs about 64 kB over the connections
//  that the next videos need. So it runs one at a time, and only while everything near the screen has what it needs. A look
//  that never ran costs nothing: the file is tried directly, and falls back to the other ways when that fails.
//

import AVFoundation
import Foundation
import OSLog

/// Looks into files for the queues, one at a time for the whole app, and remembers what it found for the next lookup.
@MainActor
final class FilmProbe {
    static let shared = FilmProbe()

    let kinds: KindCache
    let store: RangeStore
    var probe = MediaProbe()
    /// Looks that were started, for tests.
    private(set) var count = 0
    private var running: Task<Void, Never>?

    init(kinds: KindCache = .shared, store: RangeStore = .shared) {
        self.kinds = kinds
        self.store = store
    }

    var isBusy: Bool { running != nil }

    /// - Parameter found: called when the look has shown something that was not known, after it was noted for the next lookup.
    func look(at file: ArchiveFile, stored: StoreFile, priority: StorePriority, found: @escaping @MainActor () async -> Void) {
        guard running == nil else { return }
        count += 1
        running = Task { [weak self, kinds, store, probe] in
            // Somebody else may have looked since the lookup
            var isNew = false
            if await kinds.kind(of: stored) == nil {
                let kind = await probe.kind(of: file, stored: stored, store: store, priority: priority)
                // Without an answer it is what the metadata says, which is nothing new
                if kind.level > .metadata {
                    await kinds.note(kind, of: stored)
                    isNew = true
                }
            }
            if isNew { await found() }
            self?.running = nil
        }
    }
}

extension PlaybackQueue {
    /// After a lookup: whether a look into the file could change how the video is played. Only when another way than the direct
    /// one is switched on, and the direct one came out first.
    func noteProbe(_ slot: QueueSlot) {
        guard configuration.methods != [.direct], slot.probe == .none, let first = slot.sources.first, first.method == .direct else { return }
        slot.probe = .wanted
    }

    /// From `checkDeadlines`. Starts the next look when nothing that the user waits for would be slower for it.
    func probeIfUseful() {
        guard configuration.methods != [.direct], isRunning, !isPaused, network.isSatisfied, memory == .normal, shortageBegan == nil,
              let current else { return }
        let probe = configuration.probe
        guard !probe.isBusy else { return }
        // The first video of a launch has the connection to itself
        if lastMove == 0, current.isLoading, !current.isSlow { return }
        // The nearest first. Where data costs money, only the next one, and one that shows that it needs another way.
        let near = [current, ahead.first].compactMap { $0 }
        let candidates = network.isGenerous ? near + ahead.dropFirst() + behind.reversed() : near
        let wanted = candidates.filter { $0.probe == .wanted && $0.video != nil && !$0.isUnavailable }
        // One that has shown nothing yet can still change its way. For the others the look serves the next failure, or tells that the
        // player leaves their sound out. A look that hangs would keep the first kind waiting, so the others come later, apart from the
        // video on screen and the next one: whoever waits for a sound waits there.
        let isNew = { (slot: QueueSlot) in !slot.hadPicture && !slot.isPrimed }
        guard let slot = wanted.first(where: { slot in isNew(slot) && near.contains { $0 === slot } })
                ?? wanted.first(where: { slot in near.contains { $0 === slot } }) ?? wanted.first(where: isNew) ?? wanted.first,
              network.isGenerous || slot === ahead.first || showsDistantSound(slot) else { return }
        // Everything else near the screen has what it needs. The video itself may be the one that does not come.
        let others = allSlots.filter { $0 !== slot && ($0 === current || liveIDs.contains($0.id)) }
        guard others.allSatisfy({ $0 === current ? $0.isReady && $0.stalledSince == nil : $0.isSwipeReady || $0.isUnavailable || $0.isSlow }),
              let file = slot.source?.file else { return }
        // Every address of the file that is known, as the lookup would give them to the store
        let mirrors = slot.sources.filter { $0.file.name == file.name }.flatMap(\.addresses)
        let stored = FilmSource(file: file, method: .indexed, mirrors: mirrors.reduce(into: []) { if !$0.contains($1) { $0.append($1) } })
            .stored(identifier: slot.identifier)
        // Looked at, or known already by then. Either way there is nothing to ask again.
        slot.probe = .done
        var descriptor = slot.descriptor
        descriptor.isRetry = false
        probe.look(at: file, stored: stored, priority: priority(of: slot)) { [weak self, weak slot, resolve] in
            // The same lookup again, which now knows what the file is
            let resolved = try? await resolve(descriptor)
            // Only its ways are wanted. A film that a list row had prepared for it goes back.
            resolved?.session?.release()
            guard let self, let slot, let resolved, slot.video?.mp4File.name == file.name else { return }
            self.route(slot, resolved.sources)
        }
    }

    /// The signature of a file that keeps its sound far from its pictures, see `startMethodRivalIfStarved`.
    private func showsDistantSound(_ slot: QueueSlot) -> Bool {
        guard slot.state == .buffering, slot.isOpened, let reading = slot.lastReading, let opened = slot.openedBytes else { return false }
        return reading.totalLoaded < 0.01 && reading.bytes > opened
    }

    /// The ways to play the video, now that its file was looked at. A video that has shown nothing yet changes to the best one at
    /// once. Otherwise they are only what the next failure falls back to.
    private func route(_ slot: QueueSlot, _ sources: [PlaybackSource]) {
        guard let first = sources.first, !slot.isUnavailable, sources != slot.sources else { return }
        let isUntouched = slot.attempts == 0 && slot.failures.isEmpty && slot.tried.isEmpty && !slot.hadPicture && !slot.isPrimed
        slot.sources = sources
        configuration.inspector.record.noteAddresses(of: slot.identifier, sources)
        guard slot.source?.method == .direct, first.way != slot.source?.way, slot.state != .waiting,
              first.file.name == slot.video?.mp4File.name else { return }
        if isUntouched {
            // The picture that somebody waits for comes from whoever has it first. Sound with the mark of MP3 can be of an older kind, and
            // the film only finds that out when it opens.
            if slot === current, slot.player != nil, let film = filmWithSound(for: slot) {
                endRace(slot)
                if giveSound(slot, film) { return }
            }
            return change(slot, to: first)
        }
        // It has shown its picture, and nobody would ever hear it: no failure comes from a player that leaves the sound out
        guard let film = filmWithSound(for: slot) else { return }
        // The one on screen is never taken away for it
        if slot.isReady, giveSound(slot, film) || slot === current { return }
        change(slot, to: film)
    }

    /// Whether the player of what the slot has now leaves out the sound.
    private func isSilent(_ slot: QueueSlot) -> Bool { slot.sources.contains { $0.id == slot.source?.id && $0.isSilent } }

    /// The film to play instead, when the player leaves out the sound of what the slot has now. When one kind of film has refused the
    /// sound, the next may have it: the index carries no MPEG-1 Layer II, and the packager does. Converting the picture too would be
    /// much work for the sound alone, and no better at it.
    func filmWithSound(for slot: QueueSlot) -> PlaybackSource? {
        guard let first = slot.sources.first, first.isStored, isSilent(slot) else { return nil }
        return slot.sources.first {
            $0.file.name == first.file.name && $0.isStored && !$0.isSilent && $0.method != .packagedConvert && slot.failures[$0.id] == nil
                && slot.tried[$0.file.name]?.contains($0.method) != true
        }
    }

    /// Whether the rival is there for the sound that the player leaves out, and not only to be faster.
    func isGettingSound(_ slot: QueueSlot) -> Bool {
        guard let rival = slot.rival else { return false }
        return rival.source.isStored && !rival.source.isSilent && isSilent(slot)
    }

    // MARK: - What the player has read itself

    /// From the player of a file, as soon as it has opened it. Under the marks `hev1` and `avc3` AVPlayer never shows a picture,
    /// although it knows the codec: the file opens, its clock runs, and the screen stays black. The player has read the mark
    /// by then, so the video leaves this way at once and goes on in its next one, with nothing counted against it.
    ///
    /// Before, it waited the two seconds after which a black video counts as one without a picture, and that was a failed
    /// attempt. The look into the file could not prevent it: looks take their turn one after the other, each takes 2 to 8
    /// seconds beside a stock that is loading, and the file itself needs 3 to fail. In a feed of films from the byte store, 18 of
    /// 25 such films had failed before their look was done. The look still comes, and tells the next lookup.
    func leaveMislabelledFile(_ slot: QueueSlot, _ item: AVPlayerItem) {
        guard configuration.methods != [.direct], let source = slot.source, source.method == .direct,
              nextWay(of: slot, after: source) != nil else { return }
        let asset = item.asset
        Task { [weak self, weak slot] in
            guard await Self.hasRelabelledPicture(asset), let self, let slot, slot.source == source, slot.player?.currentItem === item,
                  !slot.hadPicture, let next = self.nextWay(of: slot, after: source) else { return }
            slot.unreadable.insert(source.file.name)
            self.change(slot, to: next)
        }
    }

    /// Another way to play the same file that has not failed.
    private func nextWay(of slot: QueueSlot, after source: PlaybackSource) -> PlaybackSource? {
        let name = source.file.name
        guard slot.unfit[name] == nil else { return nil }
        return slot.sources.first {
            $0.file.name == name && $0.isStored && slot.failures[$0.id] == nil && slot.tried[name]?.contains($0.method) != true
        }
    }

    /// Whether every picture track of an opened file bears a mark that AVPlayer does not show, see `MediaKind.Picture.isRelabelled`.
    /// The tracks of an item that is ready are loaded, so this does not wait for the network.
    static func hasRelabelledPicture(_ asset: AVAsset) async -> Bool {
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty else { return false }
        for track in tracks {
            guard let descriptions = try? await track.load(.formatDescriptions), !descriptions.isEmpty,
                  descriptions.allSatisfy({ MediaKind.Picture("", tag: tag($0.mediaSubType.rawValue)).isRelabelled }) else { return false }
        }
        return true
    }

    /// The four letters of a kind of media, as they stand in the file.
    private static func tag(_ code: FourCharCode) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, as: UTF8.self)
    }

    /// Nothing has failed, and another way is better now.
    func change(_ slot: QueueSlot, to source: PlaybackSource) {
        Logger.videoPlayback.notice("\(slot.identifier) is played as \(source.method.rawValue) from now on")
        SwipeMetrics.event("slot_rerouted", ["feed": configuration.feedName, "id": slot.identifier, "method": source.method.rawValue])
        let old = slot.video?.asset
        park(slot)
        // Its requests would go on for a minute, also without a player
        if let old, !allSlots.contains(where: { $0 !== slot && $0.video?.asset === old }) { old.cancelLoading() }
        if setSource(slot, source) {
            slot.forgetData()
            slot.state = .idle
        } else {
            useNextSource(slot)
        }
        publish()
        scheduleUpdate()
    }
}
