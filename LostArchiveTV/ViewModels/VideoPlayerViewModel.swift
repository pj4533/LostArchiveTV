//
//  VideoPlayerViewModel.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import AVFoundation
import Combine
import OSLog
import SwiftUI

/// The home feed: random videos from the active preset. `PlaybackQueue` loads, plays and repairs them.
@MainActor
class VideoPlayerViewModel: BaseVideoViewModel, VideoProvider {
    let favoritesManager: FavoritesManager
    let feedQueue: PlaybackQueue
    var queue: PlaybackQueue? { feedQueue }

    /// True until the first video is on screen.
    @Published var isInitializing = true

    private var pool: HomeFeedPool
    private var feedSubscriptions = Set<AnyCancellable>()
    private var slotSubscription: AnyCancellable?
    private var launchWatch: Task<Void, Never>?

    /// How long the loading screen stays alone before it says that something is wrong. Loading goes on.
    private static let launchPatience = 20.0

    /// - Parameter queue: the feed to play. Tests pass their own.
    init(favoritesManager: FavoritesManager, queue: PlaybackQueue? = nil) {
        self.favoritesManager = favoritesManager
        feedQueue = queue ?? Self.makeQueue()
        pool = .current()
        super.init()

        // The queue knows how much is buffered. Asking the player as well would hold up the main thread.
        currentBufferingMonitor = nil
        nextBufferingMonitor = nil
        previousBufferingMonitor = nil

        SharedViewModelProvider.shared.videoPlayerViewModel = self
        PreloadingIndicatorManager.shared.registerActiveProvider(self)
        followQueue()
        observeSettings()
        start()
    }

    private static func makeQueue() -> PlaybackQueue {
        let archiveService = ArchiveService()
        let resolver = VideoResolver(archiveService: archiveService)
        var configuration = PlaybackQueue.Configuration()
        configuration.feedName = "VideoPlayerViewModel"
        return PlaybackQueue(source: RandomFeedSource(archiveService: archiveService), configuration: configuration,
                             resolve: { try await resolver.resolve($0) })
    }

    // MARK: - Feed

    private func start() {
        feedQueue.start()
        watchLaunch()
    }

    /// The button on the error screen.
    func retry() {
        clearError()
        feedQueue.revalidate()
        watchLaunch()
    }

    private func watchLaunch() {
        launchWatch?.cancel()
        guard feedQueue.current == nil else { return }
        launchWatch = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.launchPatience)) } catch { return }
            guard let self, self.feedQueue.current == nil, self.errorMessage == nil else { return }
            self.showLaunchError("The Internet Archive is not responding. Still trying to load a video.")
        }
    }

    private func showLaunchError(_ message: String) {
        errorMessage = message
        isInitializing = false
    }

    private func followQueue() {
        feedQueue.onCurrentPlayer = { [weak self] slot, player in
            self?.playbackManager.follow(player, url: slot.video?.videoURL)
        }
        feedQueue.$current
            .sink { [weak self] slot in self?.show(slot) }
            .store(in: &feedSubscriptions)
        feedQueue.$health
            .removeDuplicates()
            .sink { [weak self] health in self?.healthDidChange(health) }
            .store(in: &feedSubscriptions)
        feedQueue.$deck
            .sink { [weak self] _ in self?.prefetchPictures() }
            .store(in: &feedSubscriptions)
    }

    private func show(_ slot: QueueSlot?) {
        // A slot without a player hands one over as soon as it has loaded
        if slot?.player == nil { playbackManager.detach() }
        slotSubscription = nil
        guard let slot else { return }
        launchWatch?.cancel()
        clearError()
        if isInitializing { isInitializing = false }
        slotSubscription = slot.$video.sink { [weak self, weak slot] video in
            guard let self, let slot else { return }
            self.showDetails(of: video, in: slot)
        }
    }

    private func showDetails(of video: CachedVideo?, in slot: QueueSlot) {
        currentIdentifier = slot.identifier
        currentCollection = slot.descriptor.identifier.collection
        currentTitle = video?.title ?? slot.identifier
        currentDescription = video?.description
        currentFilename = video?.mp4File.name
        totalFiles = video?.totalFiles ?? 0
    }

    private func healthDidChange(_ health: PlaybackQueue.Health) {
        guard feedQueue.current == nil else { return }
        switch health {
        case .offline:
            showLaunchError(NetworkError.noInternetConnection.localizedDescription)
        case .exhausted:
            showLaunchError("No videos found for the home feed. Choose another preset in Settings.")
        case .ok where errorMessage != nil:
            clearError()
            isInitializing = true
            watchLaunch()
        case .ok, .recovering:
            break
        }
    }

    /// Pictures for the videos that quick flicks can reach before they have loaded.
    private func prefetchPictures() {
        let count = feedQueue.network.isConstrained ? 2 : 6
        let slots = feedQueue.ahead.prefix(count) + feedQueue.behind.suffix(2)
        StillFrameLoader.shared.prefetch(slots.compactMap(\.stillFrames.last) + slots.prefix(3).compactMap(\.stillFrames.first))
    }

    // MARK: - Settings

    private func observeSettings() {
        HomeFeedPool.settingsChanges()
            // One action in the settings can save several times
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.applySettings(.current()) }
            .store(in: &feedSubscriptions)
    }

    /// Brings the videos coming up in line with changed settings. The current one and the ones seen stay.
    func applySettings(_ new: HomeFeedPool) {
        let change = new.change(from: pool)
        pool = new
        switch change {
        case .none: return
        case .removed(let identifiers): identifiers.forEach(feedQueue.evict)
        case .replaced: feedQueue.reset(keepingCurrent: true)
        }
        Logger.metadata.info("Home feed settings changed: \(String(describing: change))")
    }

    // MARK: - Playback control

    override func pausePlayback() async { feedQueue.setPlaying(false) }

    override func resumePlayback() async { feedQueue.setPlaying(true) }

    override func restartVideo() {
        guard feedQueue.current?.isReady == true else { return }
        feedQueue.setPlaying(true)
        playbackManager.seekToBeginning()
    }

    // Changing the rate starts a player, which must not happen before its video is ready.
    override func setTemporaryPlaybackRate(rate: Float) {
        guard feedQueue.current?.isReady == true else { return }
        super.setTemporaryPlaybackRate(rate: rate)
    }

    override func resetPlaybackRate() {
        guard let player, player.rate > 0 else { return }
        super.resetPlaybackRate()
    }

    func pauseBackgroundOperations() async { feedQueue.setPaused(true, reason: .trim) }

    func resumeBackgroundOperations() async { feedQueue.setPaused(false, reason: .trim) }

    /// The home feed is behind another tab or screen.
    func setHidden(_ isHidden: Bool) { feedQueue.setPaused(isHidden, reason: .hidden) }

    func scenePhaseDidChange(_ phase: ScenePhase) {
        switch phase {
        case .inactive:
            feedQueue.noticeUserPause()
        case .background:
            feedQueue.setPaused(true, reason: .background)
        case .active:
            feedQueue.setPaused(false, reason: .background)
            feedQueue.revalidate()
        @unknown default:
            break
        }
    }

    // MARK: - Current video

    /// The permanent address. The player can use one that names a server.
    override var currentVideoURL: URL? { feedQueue.current?.video?.videoURL }

    override var isFavorite: Bool { feedQueue.current.map(isFavorite) ?? false }

    func isFavorite(_ slot: QueueSlot) -> Bool {
        slot.video.map(favoritesManager.isFavorite) ?? favoritesManager.isFavoriteIdentifier(slot.identifier)
    }

    override func toggleFavorite() {
        guard let video = feedQueue.current?.video else { return }
        Logger.metadata.info("Toggling favorite status for video: \(video.identifier)")
        favoritesManager.toggleFavorite(video)
        objectWillChange.send()
    }
}
