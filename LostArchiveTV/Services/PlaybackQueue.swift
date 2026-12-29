//
//  PlaybackQueue.swift
//  LostArchiveTV
//

import AVFoundation
import Combine
import Foundation
import OSLog
import UIKit

/// The videos of one feed: the one on screen, the ones already seen, and the ones coming up.
///
/// The videos around the current one hold real players that are loaded, positioned and paused, so that a swipe in
/// either direction plays at once. This is the only source of "next", "previous" and "ready".
///
/// The videos beyond those are "primed": a player loads their first seconds and is released again. The asset keeps the
/// data, so that the next player is ready in a few tenths of a second, without a decoder or a download until then.
/// Quick flicks live on this stock, because loading a video takes longer than the time between two flicks.
///
/// Rules:
/// - `advance()` and `goBack()` succeed whenever there is a video on that side. One that is not ready becomes
///   current all the same, and starts by itself as soon as it can.
/// - A slow video is never dropped. In an unordered feed a ready one goes ahead of it while it keeps loading.
/// - Only a video proven unplayable, or one that the app has no way to play yet, is passed over, and only in an unordered feed.
///   A list keeps its place. See `PlaybackQueue+Verdicts`.
@MainActor
final class PlaybackQueue: ObservableObject {
    typealias Resolver = @Sendable (FeedDescriptor) async throws -> ResolvedVideo

    enum Direction: String { case forward = "next", backward = "prev" }

    enum PauseReason: Hashable { case trim, background, hidden }

    enum Health: Equatable {
        case ok
        case offline
        /// Several videos in a row would not play. New ones are added more slowly.
        case recovering(failures: Int)
        /// The feed has nothing to offer.
        case exhausted
    }

    /// How much may stay loaded after a memory warning.
    enum Memory {
        case normal
        /// As many players as usual, but no data for videos without one.
        case recovering
        /// Only the nearest videos.
        case tight
    }

    struct Configuration {
        /// Used as the feed name in log lines.
        var feedName = "queue"
        /// Videos kept loaded in the direction of travel. Cellular and Low Data Mode reduce it.
        var lookahead = 3
        /// Videos kept loaded on the other side.
        var trailing = 2
        /// Loaded videos are kept up to this distance, because keeping them costs no data.
        var keep = 3
        /// Videos to prime on a good network, counted from the current one, in the direction of travel and on the other
        /// side. Each costs about 3 MB of data.
        var primeDepth = 12
        var primeOther = 8
        /// This many more while the user flicks.
        var flickExtra = 4
        /// Videos on each side whose downloaded data stays in memory after their player is gone, when nothing is
        /// primed. The ones further away keep only their place, details and position.
        var keepData = 5
        /// What all videos may hold together. Those with a player go first, but leave a quarter to the stock. There, the
        /// nearest go first. A video takes 2 to 15 MB, more from a fast server, because the data goes on arriving until its
        /// player is gone. Nil in the app: then it follows the memory of the device and of the app, see `MemoryBudget`.
        var mostBytes: Int64?
        /// Where that comes from. Nil is the one of the app.
        var ledger: MemoryLedger?
        /// This many more are primed in the direction of travel while there is room to spare.
        var roomyExtra = 4
        /// A swipe that follows the one before within this many seconds may find a video without anything loaded. Then it starts from
        /// another place of the same video, if one is there. Whoever watches for longer always gets a new place.
        var borrowsWithin = 3.0
        /// How long next and previous wait before they decode their first pictures again, see `refreshPreroll`.
        var prerollAge = 20.0
        /// A paused player goes on downloading, whatever its forward buffer is set to. With this much, a video that is not
        /// next or previous gives its player up.
        var fullBytes: Int64 = 16_000_000
        /// Where data costs money: with this much waiting in the direction of travel, only the nearest few are primed.
        var meteredBytes: Int64 = 40_000_000
        /// Where data costs money, the next and previous videos do so after this many seconds without a swipe, until a
        /// finger touches the video.
        var dwellAfter = 2.0
        /// The same on wifi, for those that hold more than `fullBytes`.
        var settledAfter = 10.0
        /// A video that holds more than `fullBytes` is replaced by a small copy when nobody has swiped or touched the video for
        /// this long. The next and previous ones wait for `settledAfter`.
        var slimsAfter = 3.0
        /// A video on screen that waits for data without getting any asks for it again after this many seconds.
        var nudgesAfter = 2.0
        /// The app asks itself for less, as after a memory warning, when it uses more than this or when no more than that is
        /// left. In MB. Nil in the app: then `MemoryBudget` says when.
        var footprintLimit: Int?
        var availableLimit: Int?
        /// Entries planned beyond the loaded ones, so that quick flicks always have somewhere to go.
        var extraPlanned = 3
        /// Planned entries whose addresses are looked up in advance.
        var extraResolved = 2
        /// Videos that may fill their first buffer at the same time. Most of a load is waiting for the server, so
        /// several at once take about as long as one. Cellular and Low Data Mode reduce it.
        var parallelLoads = 5
        /// After this many seconds a load no longer keeps the next one from starting. Archive.org often gives each
        /// connection only 0.2 MB a second, however fast the line is, and then more videos at once do load sooner.
        var makesRoomAfter = 2.0
        /// The most players at the same time, with the one on screen and its neighbours. New loads wait for a place. Each may
        /// take a decoder, and a phone has only so many.
        var mostPlayers = 10
        /// Films from the byte store that are prepared without a player at the same time. They share its few connections in turn, so with
        /// more of them each one takes longer, also the one that the user comes to next.
        var mostPreparing = 8
        /// A film that has got nothing for this many seconds does not take one of these places: its server is silent, and may stay so for
        /// minutes. But no more than `mostSilent` of them wait like that.
        var silentAfter = 8.0
        var mostSilent = 16
        /// Lookups for videos to prime at the same time.
        var parallelLookups = 5
        /// Slow videos per side that keep a player.
        var slowPlayers = 2
        /// Slots remembered on each side.
        var historyLimit = 50
        /// Loading longer than this is slow. Nothing is given up.
        var slowAfter = 6.0
        /// No new data for this long means trying another source. Grows with each round.
        var stallDeadline = 8.0
        /// The same for an item's own server, once the video has opened. Some servers answer and then send next to
        /// nothing, while the permanent address leads to another server that works.
        var directStallDeadline = 4.0
        var lookupDeadline = 12.0
        /// iOS suspends an app a few seconds after it left the screen.
        var suspendedAfter = 4.0
        /// Waits between rounds of attempts. The last one repeats.
        var backoff = [1.0, 2, 4, 8, 15, 30, 60]
        /// The ways to play a file that are switched on.
        var methods = MethodRouter.Settings.app.methods
        /// Whether AirPlay is in use, which changes the order of the ways. Whoever looks videos up must go by the same one.
        var route = ExternalRoute.shared
        /// The films that are played from the byte store.
        var films = FilmSessions.shared
        /// Knows the black bars of the files. Nil is the one of the app.
        var shapes: PictureShapes?
        /// Looks into files whose metadata says too little.
        var probe = FilmProbe.shared
        /// Who asks the servers when a video seems to be gone, and what that takes to be true.
        var inspector = ItemInspector.shared
        var proof = Proof.Rules()
        /// In Home, a video that has had trouble for this many seconds makes room for others, when more than
        /// `mostWaiting` do. The feed offers it again later.
        var putsBackAfter = 30.0
        var mostWaiting = 6
        /// How long after a memory warning the first limits end. The others last twice as long.
        var memoryQuiet = 60.0
        /// How long the queue holds fewer players after the device ran out of decoders.
        var shortageQuiet = 30.0
        var tick = 0.25
        /// How fast the servers were lately.
        var servers = ServerRecord.shared
        /// Videos that may load from two servers at once, besides the one on screen. See `PlaybackQueue+Race`.
        var rivals = 2
        /// A load that takes twice as long as usual, but at least this many seconds, gets a rival. For the video on screen
        /// half of that is enough.
        var rivalAfter = 3.0
        /// Data that losing loads may cost, besides a quarter of everything loaded.
        var rivalBytes: Int64 = 20_000_000
        /// Forward buffer of videos that are not on screen. A wish: the player downloads on regardless for these files. Only
        /// letting go of the player stops it, see `fullBytes` and `dwellAfter`.
        var neighbourBuffer = 10.0
    }

    /// The current slot with its nearest neighbours, in feed order, and where they are on an endless strip of pages.
    struct Deck: Equatable {
        struct Page: Equatable, Identifiable {
            let slot: QueueSlot
            /// Position on the strip. A slot keeps it while the user moves past, so a page never jumps on screen.
            let place: Int
            var id: UUID { slot.id }

            static func == (lhs: Page, rhs: Page) -> Bool { lhs.slot === rhs.slot && lhs.place == rhs.place }
        }

        var pages: [Page] = []
        /// The place of the current slot.
        var place = 0
    }

    // MARK: - What views see

    /// What to put on screen. Changes in one step with every move.
    @Published private(set) var deck = Deck()
    @Published private(set) var current: QueueSlot?
    @Published private(set) var next: QueueSlot?
    @Published private(set) var previous: QueueSlot?
    @Published private(set) var canAdvance = false
    @Published private(set) var canGoBack = false
    @Published private(set) var health: Health = .ok

    /// Called when the current slot gets a player: on landing, when a slow one has loaded, and after a retry.
    /// The queue unmutes, positions and starts the player itself.
    var onCurrentPlayer: ((QueueSlot, AVPlayer) -> Void)?

    /// A video that somebody has prepared already, so that it needs no lookup.
    var prepared: ((FeedDescriptor) -> ResolvedVideo?)?

    // MARK: - State

    let source: FeedSource
    let resolve: Resolver
    let configuration: Configuration

    /// Slots before the current one. The last is the nearest.
    var behind: [QueueSlot] = []
    /// Slots after the current one. The first is the nearest.
    var ahead: [QueueSlot] = []
    var direction = Direction.forward
    var network = NetworkConditions()
    /// When the network last changed. Nil once every connection from before has been checked.
    private var networkChanged: Double?
    var isRunning = false
    /// False once the user pauses. Every landing sets it back to true.
    private(set) var wantsPlayback = true
    private(set) var isInteracting = false
    private(set) var pauseReasons: Set<PauseReason> = []
    private(set) var memory = Memory.normal
    private var memoryWarnedAt: Double?
    private var lastMemoryCheck = 0.0
    /// What the videos may hold, as the last plan knew it.
    var plannedBytes: Int64 = 0
    /// The list or the pool of videos changed, so the ones coming up have to be chosen again.
    var needsReplan = false
    /// Entries to remove as soon as no finger is on the video.
    var evicted: Set<String> = []
    /// While the user flicks faster than anyone can watch, only the video on screen loads. Creating and dropping
    /// dozens of players a second can lock up AVFoundation.
    var flickHold: Double?
    var lastMove = 0.0
    /// The last swipe or touch.
    private(set) var lastActivity = 0.0
    /// Seconds between the last two moves.
    var lastInterval = Double.infinity
    private var place = 0
    /// The slots that hold a player until the user has moved away from them. Any other slot with a player is priming.
    var liveIDs: Set<UUID> = []
    /// Bytes that loads brought in, and the part of it that was for nothing because another server was first.
    var usedBytes: Int64 = 0
    var lostBytes: Int64 = 0
    /// What a primed video took lately, on average. A guess for the ones that have not loaded yet.
    var typicalBytes: Int64 = 5_000_000
    /// When a video last showed that the device can decode.
    var lastPicture = 0.0
    /// When the device last ran out of decoders. Nil once that is long enough ago.
    var shortageBegan: Double?

    /// Identifiers planned in an unordered feed, oldest first.
    var recent: [String] = []
    /// What Home passes over, by identifier, and why.
    @Published var unplayable: [String: Verdict] = [:]
    /// The same for single videos of an item, by identifier and file name. Also in a list, where the same one can come again.
    var endedVideos: [String: [String: Verdict]] = [:]
    /// Videos that were set aside although it may have been the device, see `PlaybackQueue+Damage`.
    var doubtful: Set<VideoKey> = []
    /// When a copy last failed in a way that may have been the device's fault.
    var doubtedAt: [VideoKey: Double] = [:]
    /// By identifier, and by identifier and file name.
    var evidence: [String: GoneEvidence] = [:]
    /// Videos in a row that were passed over.
    var failureStreak = 0
    var planHold: Double?
    var isUpdateScheduled = false
    /// The video that is being replaced by a small copy. One at a time.
    var slimming: SlimCopy?
    /// Another feed plays, see `rest()`.
    private(set) var isResting = false
    private(set) var pausedAt: Double?
    private var wasFlicking = false

    /// Looks up the ways of the videos again, see `routeDidChange`.
    var rerouting: Task<Void, Never>?
    /// When AirPlay last came or went.
    var routeChanged = -Double.infinity

    private var ticker: Task<Void, Never>?
    private var networkTask: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []
    private let connectivity: AsyncStream<NetworkConditions>
    private var lastTick = 0.0
    private var backgroundSince: Double?
    /// Waits for the films, after the user has come back.
    private var returning: Task<Void, Never>?
    /// Why the current player stopped. Nil while it plays.
    private var stopReason: AVPlayer.RateDidChangeReason?
    private var resumesAfterInterruption = false
    /// When `setPlaying(false)` last stopped the video.
    private var stoppedAt: Double?
    private var logged: [Direction: (slot: UUID?, player: ObjectIdentifier?, ready: Bool)] = [:]

    var isPaused: Bool { !pauseReasons.isEmpty }
    var now: Double { ProcessInfo.processInfo.systemUptime }
    var allSlots: [QueueSlot] { behind + (current.map { [$0] } ?? []) + ahead }

    init(source: FeedSource, configuration: Configuration = Configuration(),
         connectivity: AsyncStream<NetworkConditions>? = nil, resolve: @escaping Resolver) {
        self.source = source
        self.configuration = configuration
        self.connectivity = connectivity ?? ConnectivityMonitor.conditions()
        self.resolve = resolve
        source.onChange = { [weak self] in self?.sourceDidChange() }

        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.memoryIsTight() } }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.rebuildPlayers() } }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: AVPlayer.rateDidChangeNotification)
            .sink { [weak self] note in
                // At once where possible, because the app can leave the screen right after the player stopped
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.rateDidChange(note) }
                } else {
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.rateDidChange(note) } }
                }
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in MainActor.assumeIsolated { self?.interruptionDidChange(note) } }
            .store(in: &subscriptions)
        // Without stored films the order never changes
        if configuration.methods != [.direct] {
            configuration.route.changes
                .receive(on: DispatchQueue.main)
                .sink { [weak self] isExternal in MainActor.assumeIsolated { self?.routeDidChange(isExternal: isExternal) } }
                .store(in: &subscriptions)
        }
        if configuration.mostBytes == nil {
            ledger.register(self, held: { [weak self] in self?.heldBytes ?? 0 }, changed: { [weak self] in self?.budgetChanged() })
        }
        networkTask = Task { [weak self, connectivity = self.connectivity] in
            for await conditions in connectivity { self?.networkDidChange(conditions) }
        }
    }

    deinit {
        ticker?.cancel()
        networkTask?.cancel()
        returning?.cancel()
        rerouting?.cancel()
    }

    // MARK: - Session

    /// Starts the feed. A list starts with the entry at `position`, which is never overtaken. An unordered feed
    /// loads several entries and starts with the first one that is ready.
    func start(at position: FeedPosition? = nil) {
        endSession()
        isRunning = true
        updateMemory()
        direction = .forward
        lastMove = 0
        lastInterval = .infinity
        startTicker()
        if !source.isUnordered,
           let first = position.flatMap({ source.descriptor(at: $0) }) ?? source.descriptor(after: nil, context: context) {
            ahead = [QueueSlot(descriptor: first, shapes: configuration.shapes)]
        }
        update()
    }

    /// Stops everything and releases every player. `start` begins again.
    func endSession() {
        isRunning = false
        stopSlimming()
        ticker?.cancel()
        ticker = nil
        allSlots.forEach(discard)
        behind = []
        ahead = []
        current = nil
        liveIDs = []
        failureStreak = 0
        planHold = nil
        // Changes to the list so far do not concern the next session. Planning again would drop the entry it starts with.
        needsReplan = false
        evicted = []
        publish()
    }

    /// The pool of videos changed. The ones already seen stay, and everything coming up is chosen again. The old next
    /// videos stay until there are new ones, and until no finger is on the video, so there is always one to swipe to.
    func reset(keepingCurrent: Bool) {
        source.reset()
        failureStreak = 0
        planHold = nil
        if keepingCurrent, isRunning {
            if current == nil {
                ahead.forEach(discard)
                ahead = []
            } else {
                needsReplan = true
            }
            update()
        } else {
            recent = []
            start()
        }
    }

    /// Removes an entry the user no longer wants, except when it is on screen.
    func evict(identifier: String) {
        evicted.insert(identifier)
        source.reset()
        update()
    }

    // MARK: - Moving

    /// Moves to the next video. Nil only when the feed has nothing after the current one.
    @discardableResult
    func advance() -> QueueSlot? { move(.forward) }

    /// Moves to the previous video. Nil only at the first one.
    @discardableResult
    func goBack() -> QueueSlot? { move(.backward) }

    private func move(_ direction: Direction) -> QueueSlot? {
        guard isRunning else { return nil }
        let isForward = direction == .forward
        if (isForward ? ahead : behind).isEmpty { plan() }
        guard let target = isForward ? ahead.first : behind.last else { return nil }

        if let left = current {
            leave(left)
            // An entry that was taken off the list while on screen is gone once the user moves on
            let isGone = left.descriptor.position.map { source.descriptor(at: $0) == nil } ?? false
            if isGone { discard(left) } else if isForward { behind.append(left) } else { ahead.insert(left, at: 0) }
        }
        if isForward { ahead.removeFirst() } else { behind.removeLast() }
        place += isForward ? 1 : -1
        self.direction = direction
        lastInterval = now - lastMove
        if lastInterval < 0.25 { flickHold = now + 0.15 }
        lastMove = now
        if isForward { borrowPlace(for: target, after: current) }
        land(on: target, how: direction.rawValue)
        return target
    }

    private func leave(_ slot: QueueSlot) {
        // Once it played, it has moved on from its first picture
        if slot.isReady { slot.picture = nil }
        slot.isPictured = false
        guard let player = slot.player else { return }
        slot.leftAt = now
        slot.goOffAir()
        player.pause()
        slot.observer?.report()
        player.isMuted = true
    }

    /// Makes a slot current. It plays at once when it is ready, and otherwise as soon as it can.
    func land(on slot: QueueSlot, how: String) {
        current = slot
        lastActivity = now
        stopReason = nil
        slot.isVisited = true
        wantsPlayback = true
        if slot.state == .waiting { slot.retryAt = now }
        // There may be room for it now
        if slot.state == .setAside(.memory) { examineAgain(slot) }
        // The device may be fine now
        if isDoubtful(slot) { examineDoubtful() }
        if slot.isReady, let remaining = slot.lastReading?.remaining, remaining < 0.5 {
            slot.player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        SwipeMetrics.landed(slot, how: how, feed: configuration.feedName, films: configuration.films, isOnScreen: { [weak self, weak slot] in
            slot != nil && self?.current === slot
        }, isWanted: { [weak self] in self.map { $0.wantsPlayback && !$0.isPaused } ?? false })
        if !slot.isReady {
            SwipeMetrics.event("landed_unready", ["dir": how, "feed": configuration.feedName, "id": slot.identifier,
                                                  "state": "\(slot.state)".components(separatedBy: "(")[0],
                                                  "slow": "\(slot.isSlow)"])
        }
        announceCurrentPlayer()
        plan()
        publish()
        logDepth()
        scheduleUpdate()
    }

    /// Hands the player of the current slot over, and starts it when it is at the right place.
    func announceCurrentPlayer() {
        guard let slot = current, let player = slot.player else { return }
        stopReason = nil
        slot.goOnAir()
        onCurrentPlayer?(slot, player)
        playCurrentIfPossible()
    }

    func playCurrentIfPossible() {
        guard let slot = current, let player = slot.player, slot.isPositioned, wantsPlayback, !isPaused else { return }
        guard player.rate == 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
        slot.observer?.playbackStarts()
        // A primed one has its first seconds, even though this player has not said so yet
        if slot.isReady || (slot.isPrimed && player.currentItem?.status == .readyToPlay) {
            // `play()` would wait until the player expects to get through the whole video without a pause. On a slow
            // server that takes seconds, with seconds of video already loaded.
            player.playImmediately(atRate: player.defaultRate)
        } else if player.rate == 0 {
            player.play()
        }
    }

    // MARK: - Control

    /// The user paused or resumed the current video.
    func setPlaying(_ isPlaying: Bool) {
        wantsPlayback = isPlaying
        stoppedAt = isPlaying ? nil : now
        if isPlaying { playCurrentIfPossible() } else { current?.player?.pause() }
    }

    /// Plays the current video from its beginning.
    func restart() {
        guard let slot = current, slot.isReady, let player = slot.player else { return }
        setPlaying(true)
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak slot, weak player] finished in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // The beginning may have to load first. Meanwhile the user can swipe on, pause or open a screen.
                    guard finished, let self, let slot, self.current === slot, let player, slot.player === player else { return }
                    self.noticeUserPause()
                    self.playCurrentIfPossible()
                }
            }
        }
    }

    /// Pauses playback and all loading while any reason holds. Reasons can come and go in any order.
    func setPaused(_ paused: Bool, reason: PauseReason) {
        let wasPaused = isPaused
        if paused { noticeUserPause() }
        if paused { pauseReasons.insert(reason) } else { pauseReasons.remove(reason) }
        if paused, reason == .trim {
            current?.observer?.handOver()
            current?.watch?.end()
        }
        guard isPaused != wasPaused else { return }
        if isPaused {
            pausedAt = now
            current?.player?.pause()
            // The clock stands still now, and the one that was just left would download without limit
            for slot in behind + ahead { limitForwardBuffer(slot, to: configuration.neighbourBuffer) }
        } else {
            pausedAt = nil
            isResting = false
            // The user is back, so the neighbours get their players
            lastActivity = now
            shiftDeadlines(by: .infinity)
            // Whatever stopped the player meanwhile was not the user. A wish to stay paused was noted before.
            stopReason = nil
            playCurrentIfPossible()
            update()
        }
    }

    /// The app went to the background, or came back. Everything that failed or was cut off meanwhile starts again.
    func setInBackground(_ isInBackground: Bool) {
        returning?.cancel()
        returning = nil
        if isInBackground {
            backgroundSince = backgroundSince ?? now
            setPaused(true, reason: .background)
            keepPictureOfFilm()
        } else if allSlots.contains(where: { $0.session != nil }) {
            // A player that asks a port before it is open again waits for seconds until it asks once more
            returning = Task { [weak self, films = configuration.films] in
                await films.whenResumed()
                guard !Task.isCancelled else { return }
                self?.finishReturn()
            }
        } else {
            finishReturn()
        }
    }

    private func finishReturn() {
        let since = backgroundSince
        // The system closes the connections of an app that it suspends, without telling
        if let since, now - since > configuration.suspendedAfter { reconnect(idleFor: 0) }
        let hasLostPlayer = since != nil && parkFilmsAfterTheBackground()
        backgroundSince = nil
        setPaused(false, reason: .background)
        revalidate()
        // Behind another tab nothing loads, and the video would have to when the user goes there
        if hasLostPlayer, !isResting { prepareReturn() }
    }

    /// The film on screen gets another player when the user comes back. Until that one shows something, this is what was
    /// there. Taken now, because the old player may have nothing to show any more by then.
    private func keepPictureOfFilm() {
        guard let slot = current, slot.isStored, slot.isReady, slot.isPositioned, let observer = slot.observer else { return }
        observer.onPicture = { [weak self, weak slot] picture in
            guard let self, let slot, slot === self.current, self.backgroundSince != nil else { return }
            slot.picture = picture
        }
        // The new player starts at the place of the last report
        observer.report()
        // In its first second, the player still has the output for the last picture
        observer.handOver()
        observer.takePicture()
    }

    /// Takes the players of all films away after the ports were closed. One that asked for a piece meanwhile asks again only after a
    /// pause that grows with every try, and nobody can tell which ones did. After half a minute, or with another port, it never goes
    /// on, and does not say so.
    ///
    /// The films keep what they have, so the next players are ready after about a tenth of a second.
    /// - Returns: whether the film on screen has lost its player.
    private func parkFilmsAfterTheBackground() -> Bool {
        let picture = current?.picture
        var isCurrent = false
        for slot in allSlots where slot.isStored && (slot.player != nil || slot.opening != nil) {
            park(slot)
            guard slot === current else { continue }
            isCurrent = true
            slot.picture = picture
        }
        return isCurrent
    }

    /// The player's own controls pause it without telling the queue. Call this before anything else can pause it or take
    /// it away, so that a video the user paused stays paused.
    func noticeUserPause() {
        // Before that, nobody has started it
        guard !isPaused, let slot = current, slot.isPositioned, let player = slot.player else { return }
        if player.timeControlStatus == .paused, stopReason == .setRateCalled { wantsPlayback = false }
    }

    private func rateDidChange(_ note: Notification) {
        guard let slot = current, let player = slot.player, note.object as? AVPlayer === player else { return }
        let isStopped = player.rate == 0
        if slot.isStored { followRate(player.rate, of: slot) }
        stopReason = isStopped ? note.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason : nil
        // The queue starts a player only when the user wants it to play. So this was the user, with the player's own
        // controls. While the queue is paused it can also be the trim screen.
        // Unless it was just paused: iOS 26 can start a player once more, for a moment, when it is paused right after it
        // started, and says so after the pause.
        if !isStopped, !isPaused, stoppedAt.map({ now - $0 > 0.3 }) ?? true { wantsPlayback = true }
    }

    /// How far a film is loaded ahead of its player, in seconds.
    static let filmAhead = 8.0

    /// At double speed the same time takes twice as much film. The store and the player both have to know.
    private func followRate(_ rate: Float, of slot: QueueSlot) {
        slot.session?.keep(ahead: Self.filmAhead * Double(max(1, rate)))
        // Telling a player takes time, and mostly nothing changes
        guard slot.forwardBuffer != SlotReadiness.neededSeconds * Double(max(1, rate)), let item = slot.player?.currentItem else { return }
        FilmSession.configure(item, rate: rate)
        slot.forwardBuffer = item.preferredForwardBufferDuration
    }

    /// A phone call or an alarm stops the player. Afterwards the video goes on, unless the user had paused it.
    private func interruptionDidChange(_ note: Notification) {
        guard let value = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
        switch AVAudioSession.InterruptionType(rawValue: value) {
        case .began:
            resumesAfterInterruption = wantsPlayback && stopReason != .setRateCalled
        case .ended:
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume), resumesAfterInterruption {
                setPlaying(true)
            }
            resumesAfterInterruption = false
        default: break
        }
    }

    /// While a finger is on the video, the next and previous videos stay what they are.
    func setInteracting(_ interacting: Bool) {
        guard isInteracting != interacting else { return }
        isInteracting = interacting
        lastActivity = now
        // Later, so that loading work does not delay the start of the page animation
        if interacting { wakeNeighbours() } else { scheduleUpdate() }
    }

    /// Tries everything that failed again now: the network returned, or the app came to the foreground.
    /// - Parameter everything: also what cannot have changed since. Only for when the user asks for it.
    func revalidate(everything: Bool = false) {
        failureStreak = 0
        planHold = nil
        reviewVerdicts(everything: everything)
        update()
    }

    /// Makes room for another feed that plays now: its players and its stock need the decoders and the memory. Only the
    /// current video keeps its player, until a small copy takes its place, and the next and previous ones their data.
    /// The rest loads again when this feed goes on.
    func rest() {
        isResting = true
        stopSlimming()
        let before = heldBytes
        for slot in allSlots where slot !== current {
            if slot.player != nil || slot.opening != nil || slot.state == .resolving { park(slot) }
            // After a while on screen each of them holds up to 33 MB, which the other feed needs
            if slot !== next && slot !== previous || slot.heldBytes > configuration.fullBytes / 2 { slot.releaseData() }
        }
        SwipeMetrics.event("queue_rest", ["feed": configuration.feedName, "before": "\(before / 1_000_000)", "held": "\(heldBytes / 1_000_000)",
                                          "current": "\((current?.heldBytes ?? 0) / 1_000_000)", "mem": "\(MemoryGauge.footprintMB)"])
        publish()
    }

    /// The other feed is gone. The current, next and previous videos load again, although this feed may still be hidden, so
    /// that they are there when the user comes back.
    func prepareReturn() {
        isResting = false
        lastActivity = now
        guard isRunning, pauseReasons == [.hidden], network.isGenerous, memory == .normal, shortageBegan == nil else { return }
        // A small copy of the current one has no player yet
        for slot in [current, next, previous].compactMap({ $0 }) where slot.video != nil && slot.state == .idle && (!slot.holdsData || slot === current) {
            startLoading(slot)
        }
    }

    // MARK: - Events

    func networkDidChange(_ conditions: NetworkConditions) {
        let returned = !network.isSatisfied && conditions.isSatisfied
        // From wifi to cellular, for example. Connections do not move along.
        let moved = network.isExpensive != conditions.isExpensive
        network = conditions
        guard returned || moved else { return update() }
        reconnect(idleFor: 1)
        networkChanged = now
        if returned { revalidate() } else { update() }
    }

    /// Starts over what waits for data on a connection that is probably gone. Waiting for the deadline instead would
    /// cost seconds, and count against a source that works. Takes a new asset, because an asset holds on to its
    /// connection.
    ///
    /// Not for films. Their players talk to this app, and the store starts over for them, piece by piece. Only when their
    /// addresses are being looked up, that has to start over too.
    /// - Parameters:
    ///   - seconds: leaves alone what received something within this time.
    ///   - time: leaves alone what began to load after this.
    private func reconnect(idleFor seconds: Double, startedBefore time: Double = .infinity) {
        for slot in allSlots where slot.isLoading || (slot === current && slot.stalledSince != nil) {
            // A video that has just started waits for a moment too, with everything it needs
            if !slot.isLoading, let reading = slot.lastReading, !reading.isDoubtful, SlotReadiness.isBuffered(reading) { continue }
            guard now - slot.lastProgress >= seconds, slot.loadStarted <= time else { continue }
            if slot.isStored {
                guard slot.state == .resolving else { continue }
                park(slot)
                slot.state = .waiting
                slot.retryAt = now
                continue
            }
            park(slot)
            slot.releaseData()
        }
    }

    private func sourceDidChange() {
        if isRunning, !source.isUnordered { needsReplan = true }
        update()
    }

    private func memoryIsTight() {
        Logger.caching.warning("Memory warning: keeping fewer videos loaded")
        memoryWarnedAt = now
        updateMemory()
        stopSlimming()
        update()
        if allSlots.contains(where: { $0.session != nil }) { configuration.films.memoryIsTight() }
        // Loading stops while the queue is paused, and with it what decides who has to go. The screen that paused it, such as
        // the trim screen, needs the memory all the more.
        if isPaused { shed() }
    }

    /// Lets go of everything that nobody needs while the queue is paused. All of it loads again.
    private func shed() {
        for slot in behind + ahead {
            if slot.player != nil || slot.opening != nil || slot.state == .resolving { park(slot) }
            if slot !== ahead.first && slot !== behind.last { slot.releaseData() }
        }
        publish()
    }

    /// Other apps cause warnings too, so the limits end when it stays quiet. In two steps, so that the same shortage
    /// does not come straight back.
    private func updateMemory() {
        let quiet = memoryWarnedAt.map { now - $0 } ?? .infinity
        memory = quiet < configuration.memoryQuiet ? .tight : quiet < configuration.memoryQuiet * 2 ? .recovering : .normal
    }

    var ledger: MemoryLedger { configuration.ledger ?? .shared }

    /// What all videos of this queue may hold together.
    var mostBytes: Int64 { configuration.mostBytes ?? ledger.bytes(for: self) }

    /// There is memory to spare for this queue, after what the others hold: next and previous keep their players, and more videos are primed.
    var isRoomy: Bool { configuration.mostBytes == nil && memory == .normal && ledger.isRoomy(for: self) }

    /// Somebody is about to need memory, or has given it back.
    private func budgetChanged() {
        guard isRunning, mostBytes != plannedBytes else { return }
        applyBudget()
    }

    private func applyBudget() {
        guard isPaused else { return update() }
        // Loading stops while the queue is paused, and with it what decides who has to go
        plannedBytes = mostBytes
        if heldBytes > plannedBytes / 4 * 5 { shed() }
    }

    /// The system warns late, and when it stops the app there is no warning at all. So the app looks every second: what the
    /// videos may hold follows the memory that is left, and far beyond that it acts as after a warning.
    private func checkMemory() {
        guard memory == .normal, now - lastMemoryCheck > 1 else { return }
        lastMemoryCheck = now
        let available = MemoryGauge.availableMB
        let isAlarming: Bool
        if configuration.footprintLimit != nil || configuration.availableLimit != nil || configuration.mostBytes != nil {
            isAlarming = MemoryGauge.footprintMB > configuration.footprintLimit ?? .max
                || (available > 0 && available < configuration.availableLimit ?? 0)
        } else {
            isAlarming = ledger.budget.isAlarming
        }
        guard isAlarming else {
            // Less than a video takes changes nothing
            if abs(mostBytes - plannedBytes) >= Self.budgetStep { applyBudget() }
            return
        }
        SwipeMetrics.event("memory_limit", ["feed": configuration.feedName, "mem": "\(MemoryGauge.footprintMB)", "available": "\(available)"])
        memoryIsTight()
    }

    private static let budgetStep: Int64 = 16_000_000

    private func rebuildPlayers() {
        AudioSessionManager().configureForPlayback()
        // Assets do not outlive the service that filled them
        for slot in allSlots where slot.player != nil || slot.holdsData {
            park(slot)
            // What a film holds is not in its asset, and its next player gets a new one
            if !slot.isStored { slot.releaseData() }
        }
        update()
    }

    // MARK: - Clock

    private func startTicker() {
        lastTick = now
        ticker = Task { [weak self, interval = configuration.tick] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                guard let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        // While the app is suspended or the main thread is busy, no data can arrive. Do not hold that against a slot.
        let gap = now - lastTick - configuration.tick
        lastTick = now
        if gap > 1 { shiftDeadlines(by: gap) }
        guard isRunning else { return }
        checkMemory()
        refreshPreroll(olderThan: configuration.prerollAge)
        if memory != .normal {
            let before = memory
            updateMemory()
            if memory != before { update() }
        }
        restNeighbours()
        slim()
        guard !isPaused else { return }
        // Without a network nobody is late. Only a video that stops on screen gives way to the offline message.
        if !network.isSatisfied { shiftDeadlines(by: gap + configuration.tick, exceptCurrent: true) }
        checkDeadlines()
        // Some had received data just before the change. Those that got nothing since are on a connection that is gone.
        if let changed = networkChanged, network.isSatisfied, now - changed >= 1 {
            networkChanged = nil
            reconnect(idleFor: 1, startedBefore: changed)
            update()
        }
        setForwardBuffers()
        // The neighbours beyond next and previous get their players again
        if wasFlicking, !isFlicking { update() }
        wasFlicking = isFlicking
        if let shortageBegan, now - shortageBegan > configuration.shortageQuiet {
            self.shortageBegan = nil
            update()
        }
        if let planHold, now >= planHold {
            self.planHold = nil
            update()
        }
        if let flickHold, now >= flickHold {
            self.flickHold = nil
            update()
        }
    }

    /// The video on screen loads as far ahead as the system likes, the others less. This matters seconds after a landing.
    /// Done with the landing itself, it held up the main thread for 10 to 40 ms, just as the page began to move.
    func setForwardBuffers() {
        if !isInteracting, now - lastMove > 0.6, let current { limitForwardBuffer(current, to: 0) }
        // Not only once the user stops swiping. Until then it would download without limit, at the cost of the next ones.
        for slot in behind + ahead where now - slot.leftAt > (isInteracting ? 1.5 : 0.5) {
            limitForwardBuffer(slot, to: configuration.neighbourBuffer)
            // It starts faster without, and needs less memory
            slot.watch?.end()
        }
    }

    /// - Parameter seconds: 0 leaves it to the system.
    private func limitForwardBuffer(_ slot: QueueSlot, to seconds: Double) {
        // A film loads ahead in the store. Its player keeps the few seconds without which it would never get ready.
        if slot.isStored {
            // It was left at double speed
            if slot !== current, slot.forwardBuffer > SlotReadiness.neededSeconds { followRate(1, of: slot) }
            return keepFilmBuffer(slot)
        }
        guard slot.forwardBuffer != seconds, let item = slot.player?.currentItem else { return }
        slot.forwardBuffer = seconds
        item.preferredForwardBufferDuration = seconds
    }

    // MARK: - Publishing

    func publish() {
        let next = ahead.first, previous = behind.last
        if self.next !== next { self.next = next }
        if self.previous !== previous { self.previous = previous }
        let deck = Deck(pages: pages(), place: place)
        if self.deck != deck { self.deck = deck }
        if canAdvance != (next != nil) { canAdvance = next != nil }
        if canGoBack != (previous != nil) { canGoBack = previous != nil }
        let health: Health = !network.isSatisfied ? .offline
            : failureStreak >= Self.streakLimit ? .recovering(failures: failureStreak)
            : isRunning && current == nil && ahead.isEmpty && !source.isLoading ? .exhausted : .ok
        if self.health != health { self.health = health }
        log(next, .forward)
        log(previous, .backward)
    }

    /// As many pages on each side as videos are kept loaded. A player decodes its first picture only once it is part
    /// of a page. With fewer pages the sound started on time, but the picture of every tenth video came up to two
    /// seconds later. For the same reason the first videos of a feed get their pages before one of them is current.
    private func pages() -> [Deck.Page] {
        let before = behind.suffix(configuration.lookahead)
        let count = current == nil && source.isUnordered ? raceLength : configuration.lookahead
        return (before + (current.map { [$0] } ?? []) + ahead.prefix(count)).enumerated().map { index, slot in
            Deck.Page(slot: slot, place: place - before.count + index)
        }
    }

    /// The test harness follows the neighbours through these lines.
    private func log(_ slot: QueueSlot?, _ direction: Direction) {
        let before = logged[direction]
        let player = slot?.player
        let state = (slot: slot?.id, player: player.map(ObjectIdentifier.init), ready: slot?.isReady ?? false)
        logged[direction] = state
        let feed = configuration.feedName, id = slot?.identifier ?? ""
        if state.player != nil, before?.player != state.player {
            SwipeMetrics.event("player_set", ["dir": direction.rawValue, "feed": feed, "id": id])
        }
        if before?.slot != state.slot || before?.ready != state.ready {
            SwipeMetrics.event("ready", [
                "dir": direction.rawValue, "feed": feed, "value": "\(state.ready)", "id": id,
                "primed": "\(slot?.isPrimed ?? false)",
                "player": player == nil ? "" : id, "buffered": String(format: "%.1f", slot?.bufferedAhead ?? 0.0),
            ])
        }
    }

    /// What all videos hold together. Two can share one asset, or one film.
    var heldBytes: Int64 { heldBytes(of: allSlots) }

    private func logDepth() {
        func ready(_ slots: some Sequence<QueueSlot>) -> Int { slots.prefix { $0.isReady }.count }
        SwipeMetrics.event("queue_depth", [
            "feed": configuration.feedName, "ahead": "\(ready(ahead))", "behind": "\(ready(behind.reversed()))",
            "planned": "\(ahead.count)", "slow": "\(allSlots.filter(\.isSlow).count)",
            "players": "\(allSlots.filter { $0.player != nil }.count)",
            "stock_ahead": "\(ahead.prefix { $0.isSwipeReady }.count)",
            "stock_behind": "\(behind.reversed().prefix { $0.isSwipeReady }.count)",
            "primed_ahead": "\(ahead.filter(\.isPrimed).count)", "primed_behind": "\(behind.filter(\.isPrimed).count)",
            "held": "\(heldBytes / 1_000_000)", "mem": "\(MemoryGauge.footprintMB)", "budget": "\(mostBytes / 1_000_000)",
            "sessions": "\(configuration.films.count)", "ports": "\(configuration.films.ports)",
        ])
    }
}
