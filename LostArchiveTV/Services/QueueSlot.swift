//
//  QueueSlot.swift
//  LostArchiveTV
//

import AVFoundation
import Foundation
import OSLog

/// One way to play one file of an item.
struct Way: Hashable {
    let file: String
    let method: PlaybackMethod
}

extension PlaybackSource {
    var way: Way { Way(file: file.name, method: method) }
}

/// What several slots have loaded into one asset. Each player on it reports the bytes of all of them, but a slot without one knows only
/// those until it lost its player. And nothing makes the asset forget, also when the slot that loaded the most has let go of it.
@MainActor
final class AssetShare {
    private(set) var bytes: Int64

    init(of slot: QueueSlot) { bytes = slot.heldBytes }

    func note(_ bytes: Int64) { self.bytes = max(self.bytes, bytes) }
}

/// The player whose picture is on screen. Apart from the slot, or everything that observes a slot would be laid out again for it.
@Observable @MainActor
final class SlotDisplay { var player: ObjectIdentifier? }

/// One video of a feed, from the moment it is planned until it leaves the queue.
///
/// Only `PlaybackQueue` changes a slot. Views may observe it, for example to show `stillFrames` until `isReady`.
@MainActor
final class QueueSlot: ObservableObject, Identifiable {
    enum State: Equatable {
        /// Planned, or parked: nothing is loading, and there is no player.
        case idle
        /// Looking up the files and addresses.
        case resolving
        /// Has a player that is not ready yet.
        case buffering
        case ready
        /// The last attempt failed. Another one follows by itself.
        case waiting
        /// Proven unplayable.
        case unavailable(Proof)
        /// The app has no way to play it yet, or not on this device now. Nothing more is loaded.
        case setAside(Need)
    }

    nonisolated let id = UUID()
    var descriptor: FeedDescriptor
    var identifier: String { descriptor.identifier.identifier }

    @Published var state: State = .idle
    @Published var video: CachedVideo? {
        didSet { if video?.mp4File.name != oldValue?.mp4File.name { updateCrop() } }
    }
    /// Kept from landing to landing, so that going back continues where the user left.
    @Published var player: AVPlayer?
    /// Reported by the page of the video.
    let display = SlotDisplay()
    var isOnDisplay: Bool { player.map { display.player == ObjectIdentifier($0) } ?? false }
    /// Loaded seconds ahead of the playhead.
    @Published var bufferedAhead = 0.0
    /// Slow to load. It keeps loading, but does not count as one of the videos kept ready.
    @Published var isSlow = false
    /// Pictures of this video to show until it plays, best first.
    @Published var stillFrames: [URL]

    /// The very picture that the video starts with, for while it has no player.
    @Published var picture: Data? {
        didSet {
            pictureFile = borrowedFrom ?? video?.mp4File.name
            if let picture, borrowedFrom == nil { measure(picture) }
        }
    }
    /// The copy of the video that `picture` is from.
    private var pictureFile: String?
    private var borrowedFrom: String?
    /// The bars of another copy can be others, so its picture is no reason not to look at this one.
    var lacksOwnPicture: Bool { picture == nil || pictureFile != video?.mp4File.name }

    /// Shows a picture that was taken before the slot went on to another copy, maybe.
    func show(_ picture: Data, of file: String?) {
        borrowedFrom = file == video?.mp4File.name ? nil : file
        self.picture = picture
        borrowedFrom = nil
    }

    /// Where the picture is in the file of `video`, when that is proven to have black bars. Stays when the player goes.
    @Published private(set) var crop: PictureCrop? {
        didSet { if crop != oldValue, isCropSeen { isCropSeen = false } }
    }
    /// The film plays, and `watch` has found nothing in the bars that `crop` cuts off, neither now nor a little later. So the picture on
    /// screen may become larger.
    @Published private(set) var isCropSeen = false
    private let shapes: PictureShapes
    /// Looks at the film while it plays, when its bars are cut off.
    var watch: PictureWatch?

    /// The asset holds the first seconds from the place where the video starts. With a player it is ready in a
    /// few tenths of a second, without waiting for the server. Stays true while it gets that player.
    @Published var isPrimed = false
    /// Where those seconds begin. A player that starts anywhere else, even at a keyframe nearby, has to ask the server.
    var primedTime: Double?
    /// Where the data begins that was loaded for the first landing. Another place in the feed that starts there too can use it, wherever
    /// this one is by now. Nil when it was loaded for a visit later.
    var loadedFrom: Double?
    /// Where its first landing begins, whatever has happened since.
    var firstStart: Double { startsOver ? 0 : video?.startPosition ?? 0 }

    var isReady: Bool { state == .ready }
    /// A swipe to it plays at once, or a moment later.
    var isSwipeReady: Bool { isReady || isPrimed }
    /// It will not play, for whichever reason. Home passes it over, and a list says so.
    var isUnavailable: Bool {
        switch state {
        case .unavailable, .setAside: return true
        case .idle, .resolving, .buffering, .ready, .waiting: return false
        }
    }
    var isLoading: Bool { state == .resolving || state == .buffering }

    // MARK: - Bookkeeping, for the queue only

    /// It is on screen and has its player. So what the player says about sound and speed is what the user chose.
    private var isOnAir = false
    /// Kept for a visit later and for another player.
    private var isSilenced = false
    private var speed: Float = 1

    /// Every player starts out silent, and is so again when the user has left the video.
    func goOnAir() {
        guard !isOnAir, let player else { return }
        isOnAir = true
        player.isMuted = isSilenced
        // A player keeps its own
        if speed != 1 { player.defaultRate = speed }
    }

    /// Before the queue silences the player or lets go of it.
    func goOffAir() {
        guard isOnAir, let player else { return }
        isOnAir = false
        isSilenced = player.isMuted
        speed = player.defaultRate
    }

    /// Order of planning, across the whole session.
    let number: Int
    /// 0 on screen, then the next ones, and then those before. The bars of the nearest films are looked for first.
    var distance = Int.max
    /// The user has seen this slot, so its place in the feed is fixed.
    var isVisited = false
    /// The place where the user left has been pictured, or cannot be.
    var isPictured = false
    /// The picture that the film on screen stands still at while it waits for bytes, for when it gets another player there.
    var standing: (time: Double, picture: Data?, file: String?)?
    /// Where the user left the video. Nil until the first landing: play from the video's start position.
    var resumeTime: Double?
    /// Where the current player has to start, and whether its playhead is there.
    var startTime = 0.0
    var isPositioned = false
    var isSeeking = false
    var seekAttempts = 0
    var observer: PlayerItemObserver?
    /// The forward buffer that the player was told. 0 is what a new player has: the system decides.
    var forwardBuffer = 0.0
    /// When it was last on screen.
    var leftAt = -Double.infinity
    var resolveTask: Task<Void, Never>?
    /// Changes whenever the slot starts or stops loading. Results that carry an older number are dropped.
    var loadNumber = 0

    /// The same video, loading from another server at the same time.
    var rival: RivalLoad?
    /// The list row that was tapped loads this video already. Until the slot takes its player.
    var rowLoad: RowLoad?
    /// No picture at the place where it should start, so it starts at the beginning.
    var startsOver = false
    /// It has shown a picture, or was ready to.
    var hadPicture = false
    /// The copies that did, each in the way that showed it. Such a copy can be played in that way, whatever happens later, with
    /// another copy or in another way.
    var shown: Set<Way> = []
    /// When it last showed one.
    var picturedAt = -Double.infinity
    /// Copies whose picture failed while no other video showed one either, so that it may be the device.
    /// By way, because a failure of one way never counts against another.
    var doubts: Set<Way> = []
    /// Places in a row that no copy could show, and that were passed over.
    var skips = 0
    /// The length that the player found.
    var length: Double?
    /// This load has had a rival, or its time was noted.
    var hadRival = false
    var isTimed = false

    // Times are system uptimes in seconds
    var loadStarted = 0.0
    /// When this load began, across retries. Nil while there is nothing to wait for.
    var loadBegan: Double?
    var lastProgress = 0.0
    var totalLoaded = 0.0
    var stalledSince: Double?
    /// When the player was last told to go on.
    var nudgedAt = 0.0
    /// Since when enough is loaded, but no picture came out of it.
    var pictureDue: Double?
    /// The video's asset may hold downloaded data, which outlives the player.
    var holdsData = false
    /// How much, about.
    var heldBytes: Int64 = 0
    /// Set when other slots use, or have used, the same asset.
    var assetShare: AssetShare?
    /// How much its first seconds took, for the decision whether it fits in again. Not what it grew to while it had a player:
    /// that made a video that was watched look five times as large as it would be when it loads again.
    var knownBytes: Int64?
    /// A small copy took the place of what it had downloaded, see `PlaybackQueue+Slimming`. It needs no player until the user
    /// is near.
    var isSlim = false
    /// The last attempt at that.
    var slimmedAt: Double?
    /// When the player began to decode the first pictures.
    var prerollStarted: Double?
    /// When it last did that again, see `PlaybackQueue.refreshPreroll`.
    var prerollRefreshed: Double?
    /// What had arrived when progress was last noticed.
    var progressBytes: Int64 = 0
    /// The player knows the video's length and tracks.
    var isOpened = false
    /// The last reading of the player. Asking the player itself could hold up the main thread.
    var lastReading: SlotReadiness.Snapshot?
    var retryAt = 0.0

    /// Failed attempts since the slot was last ready.
    var attempts = 0
    /// Times that every source failed.
    var round = 0
    var sources: [PlaybackSource] = []
    /// Only `PlaybackQueue.setSource` and `share` change it.
    var source: PlaybackSource?
    /// The film, when the source is a stored one. The slot is one of its owners. Nil after the data was let go.
    var session: FilmSession?
    var isStored: Bool { source?.isStored ?? false }
    /// Waits for the film: until it is open, prepared or going on again.
    var opening: Task<Void, Never>?
    /// The film gets its first seconds and its first picture without a player, see `PlaybackQueue.prepareFilm`. Until that is
    /// done, `opening` is not about to become a player.
    var isPreparing = false
    /// Only a player can show the first picture of this film, so it gets its first seconds with one, like a file.
    var primesWithPlayer = false
    /// When its film last waited for bytes while this player had it. An item that waits too long is dead and does not say so.
    var starvedAt: Double?
    /// What the film was last told about who waits for it.
    var toldPriority: StorePriority?
    /// Nobody has looked into the file yet, and a look could show a better way to play it. See `PlaybackQueue+Probe`.
    var probe = Probe.none

    enum Probe { case none, wanted, done }
    /// What had arrived when the file was open.
    var openedBytes: Int64?
    /// Sources that failed in this round, with their reasons, by their `id`.
    var failures: [String: PlaybackFailure] = [:]
    /// The methods that failed for a file with everything they needed, by its name. They would fail again, from wherever.
    var tried: [String: Set<PlaybackMethod>] = [:] {
        didSet { for (name, methods) in tried where methods.contains(.direct) { unreadable.insert(name) } }
    }
    /// Files that AVFoundation cannot show, by name, whoever found out. The trim screen could not either, so it needs a film made of
    /// them. Unlike `tried` this stays when the video plays well in another way, because it is about the file.
    var unreadable: Set<String> = []
    /// Why each of them failed.
    var reasons: [Way: PlaybackFailure] = [:]
    /// Files that are here and did not play in any way, by name. They are not loaded again.
    var unfit: [String: PlaybackFailure] = [:]
    /// Waits in a row. Each is longer than the one before.
    var waits = 0
    /// Times in a row that the device had no decoder or memory left for it.
    var shortages = 0

    private static var count = 0

    init(descriptor: FeedDescriptor, shapes: PictureShapes? = nil) {
        self.shapes = shapes ?? .shared
        Self.count += 1
        number = Self.count
        self.descriptor = descriptor
        stillFrames = [ArchiveAddress.itemPicture(identifier: descriptor.identifier.identifier)].compactMap { $0 }
        self.shapes.register(self)
    }

    /// Looks for black bars in a picture of this video, also when it is not kept.
    func measure(_ picture: Data) {
        if let video { shapes.note(picture, of: video) }
    }

    /// The same for bars that were found while the film plays.
    /// - Parameter isAll: whether these are enough to know that nothing is lost now.
    func measured(_ bars: [PictureBars], isAll: Bool) {
        guard let video else { return }
        for bars in bars { shapes.note(bars, of: video) }
        // These bars can just have made the crop smaller
        if isAll, !isCropSeen, let crop, !bars.contains(where: crop.cuts) { isCropSeen = true }
    }

    /// For `PictureShapes`, when it knows more about a file.
    func updateCrop() {
        let new = shapes.crop(of: video)
        if new != crop { crop = new }
    }

    deinit {
        guard let session else { return }
        // Its film would go on loading for nobody
        Logger.videoPlayback.error("A slot is gone and still had a film")
        Task { @MainActor in session.release() }
    }

    /// Lets go of the downloaded data, which only a new asset can do.
    func releaseData() {
        guard player == nil, let source else { return }
        if source.isStored {
            guard session != nil || holdsData else { return }
            session?.release()
            session = nil
            return forgetData()
        }
        guard holdsData else { return }
        let old = video?.asset
        video = video?.playing(from: source)
        // Freeing megabytes takes milliseconds, and this follows a landing
        DispatchQueue.global(qos: .utility).async { withExtendedLifetime(old) {} }
        forgetData()
    }

    /// The same file of the same item. A list that has come round again has every video more than once.
    func isSameVideo(as other: QueueSlot) -> Bool {
        guard identifier == other.identifier, let file = video?.mp4File.name else { return false }
        return file == other.video?.mp4File.name
    }

    /// Uses what another slot has loaded of the same video.
    /// - Parameter time: where this one can begin with it. Nil when it begins somewhere else. Then it still has to load its own seconds,
    ///   but the index is there. The same when the user has left this one somewhere else.
    func share(_ other: QueueSlot, from time: Double?) {
        guard let source = other.source, let asset = other.video?.asset, other.session != nil || !source.isStored else { return }
        // Before the old one is let go: it can be the same
        other.session?.retain()
        session?.release()
        session = other.session
        video = video?.playing(from: source, asset: source.isStored ? nil : asset)
        self.source = source
        holdsData = true
        // The film is counted where it was loaded
        heldBytes = source.isStored ? 0 : other.heldBytes
        if !source.isStored {
            let share = other.assetShare ?? AssetShare(of: other)
            (other.assetShare, assetShare) = (share, share)
            knownBytes = other.knownBytes
        }
        guard let time else { return }
        if let resumeTime, abs(resumeTime - time) > 1 { return }
        primedTime = time
        loadedFrom = resumeTime == nil ? time : nil
        picture = other.isPrimed && other.primedTime == time ? other.picture : nil
        isPrimed = true
    }

    /// The video has a new asset, or will get one.
    func forgetData() {
        holdsData = false
        isSlim = false
        heldBytes = 0
        assetShare = nil
        if player == nil, bufferedAhead != 0 { bufferedAhead = 0 }
        primedTime = nil
        loadedFrom = nil
        if picture != nil { picture = nil }
        if isPrimed { isPrimed = false }
        primesWithPlayer = false
    }

    /// For the log: what a landing finds.
    var landingState: String {
        switch state {
        case .ready: return "ready"
        case .unavailable: return "unavailable"
        case .setAside: return "set_aside"
        case _ where isPrimed: return "primed"
        case .waiting: return "waiting"
        case .idle: return video == nil ? "planned" : "parked"
        case .resolving, .buffering: return "loading"
        }
    }

    /// For the log: what kind of file it is. Only its extension, until the app looks into files.
    var kindName: String { (source?.file.name as NSString?)?.pathExtension.lowercased() ?? "" }
    /// For the log: how its bytes reach the player.
    var methodName: String { (source?.method ?? .direct).rawValue }

    /// Stops loading and lets go of the player.
    func releasePlayer() {
        loadNumber += 1
        resolveTask?.cancel()
        resolveTask = nil
        opening?.cancel()
        opening = nil
        isPreparing = false
        starvedAt = nil
        toldPriority = nil
        openedBytes = nil
        rowLoad?.stop()
        rowLoad = nil
        rival?.stop()
        rival = nil
        hadRival = false
        isTimed = false
        progressBytes = 0
        watch?.end()
        watch = nil
        observer?.invalidate()
        observer = nil
        forwardBuffer = 0
        goOffAir()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPositioned = false
        isSeeking = false
        seekAttempts = 0
        bufferedAhead = 0
        totalLoaded = 0
        stalledSince = nil
        pictureDue = nil
        prerollStarted = nil
        prerollRefreshed = nil
        lastReading = nil
        isOpened = false
    }
}
