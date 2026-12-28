//
//  QueueFeedViewModel.swift
//  LostArchiveTV
//

import AVFoundation
import Combine
import OSLog
import SwiftUI

/// What every video feed has in common. `PlaybackQueue` loads, plays and repairs the videos. This class describes the
/// current one to the views and passes on what the user does.
@MainActor
class QueueFeedViewModel: BaseVideoViewModel {
    let favoritesManager: FavoritesManager
    let feedQueue: PlaybackQueue

    var feedSubscriptions = Set<AnyCancellable>()
    private var slotSubscription: AnyCancellable?

    init(favoritesManager: FavoritesManager, queue: PlaybackQueue) {
        self.favoritesManager = favoritesManager
        feedQueue = queue
        super.init()
        followQueue()
    }

    // MARK: - Current video

    private func followQueue() {
        feedQueue.onCurrentPlayer = { [weak self] slot, player in
            self?.playbackManager.follow(player, url: slot.video?.videoURL)
        }
        feedQueue.$current
            .sink { [weak self] slot in self?.show(slot) }
            .store(in: &feedSubscriptions)
        feedQueue.$deck
            .sink { [weak self] _ in self?.prefetchPictures() }
            .store(in: &feedSubscriptions)
    }

    /// Everything shown about the current video follows from its slot, so it can never belong to another one.
    func show(_ slot: QueueSlot?) {
        // A slot without a player hands one over as soon as it has loaded
        if slot?.player == nil { playbackManager.detach() }
        slotSubscription = nil
        guard let slot else { return }
        clearError()
        slotSubscription = slot.$video.sink { [weak self, weak slot] video in
            guard let self, let slot else { return }
            self.showDetails(of: video, in: slot)
        }
    }

    private func showDetails(of video: CachedVideo?, in slot: QueueSlot) {
        let text = text(for: slot, video: video)
        currentIdentifier = slot.identifier
        currentCollection = slot.descriptor.identifier.collection
        currentTitle = text.title ?? slot.identifier
        currentDescription = text.description
        totalFiles = video?.totalFiles ?? 0
    }

    /// Title and description. A list knows them before the video has loaded.
    func text(for slot: QueueSlot, video: CachedVideo?) -> (title: String?, description: String?) {
        (video?.title, video?.description)
    }

    /// Where a video is, or will start. For the one on screen it follows the clock: read it only in a view that shows it.
    func time(of slot: QueueSlot) -> VideoTime? {
        let clock = playbackManager, isCurrent = slot === feedQueue.current
        let time = isCurrent && clock.player != nil && clock.currentTime > 0 ? clock.currentTime
            : slot.lastReading?.time ?? slot.resumeTime ?? slot.video?.startPosition
        let duration = duration(of: slot, isCurrent: isCurrent)
        return time.map { VideoTime(current: $0, duration: duration.isFinite ? duration : 0) }
    }

    private func duration(of slot: QueueSlot, isCurrent: Bool) -> Double {
        if isCurrent, playbackManager.videoDuration > 0 { return playbackManager.videoDuration }
        if let reading = slot.lastReading, let remaining = reading.remaining { return reading.time + remaining }
        return slot.video?.mp4File.duration ?? 0
    }

    /// Pictures for the videos that quick flicks can reach before they have loaded.
    private func prefetchPictures() {
        let count = feedQueue.network.isConstrained ? 2 : 6
        let slots = feedQueue.ahead.prefix(count) + feedQueue.behind.suffix(2)
        StillFrameLoader.shared.prefetch(slots.compactMap(\.stillFrames.last) + slots.prefix(3).compactMap(\.stillFrames.first))
    }

    // MARK: - Playback control

    override func pausePlayback() async { feedQueue.setPlaying(false) }

    override func resumePlayback() async { feedQueue.setPlaying(true) }

    /// The same as swiping, for people who use a button.
    func showNextVideo() {
        guard feedQueue.canAdvance else { return }
        resetPlaybackRate()
        feedQueue.advance()
    }

    func showPreviousVideo() {
        guard feedQueue.canGoBack else { return }
        resetPlaybackRate()
        feedQueue.goBack()
    }

    override func restartVideo() { feedQueue.restart() }

    // Changing the rate starts a player, which must not happen before its video is ready.
    override func setTemporaryPlaybackRate(rate: Float) {
        guard feedQueue.current?.isReady == true else { return }
        super.setTemporaryPlaybackRate(rate: rate)
    }

    override func resetPlaybackRate() {
        guard let player, player.rate > 0 else { return }
        super.resetPlaybackRate()
    }

    /// Where trimming starts. Read before the download, because the player can lose its video meanwhile.
    struct TrimStart: Equatable {
        let time: CMTime
        let duration: CMTime

        /// The same moment in a file that can hold only a part of the video.
        func inside(_ file: ClipFile) -> TrimStart {
            guard let part = file.seconds else { return self }
            let length = part.upperBound - part.lowerBound
            return TrimStart(time: CMTime(seconds: min(max(0, time.seconds - part.lowerBound), length), preferredTimescale: 60_000),
                             duration: CMTime(seconds: length, preferredTimescale: 60_000))
        }
    }

    /// Pauses the current video for trimming. Nil, without a pause, when it has not loaded: then nobody knows yet
    /// where in the video to start.
    func beginTrimming() -> TrimStart? {
        guard feedQueue.current?.isReady == true, let time = currentVideoTime, let duration = currentVideoDuration,
              time.isNumeric, duration.isNumeric else { return nil }
        feedQueue.setPlaying(false)
        return TrimStart(time: time, duration: duration)
    }

    func scenePhaseDidChange(_ phase: ScenePhase) {
        switch phase {
        case .inactive:
            feedQueue.noticeUserPause()
        case .background:
            feedQueue.setInBackground(true)
        case .active:
            feedQueue.setInBackground(false)
        @unknown default:
            break
        }
    }

    /// The permanent address. The player can use one that names a server.
    override var currentVideoURL: URL? { feedQueue.current?.video?.videoURL }

    /// The whole file, except for films that AVFoundation cannot read itself: of those, the part that is on screen.
    override var currentClipSource: ClipSource? {
        guard let slot = feedQueue.current, let source = slot.source, let session = slot.session,
              source.needsPieces || slot.unreadable.contains(source.file.name),
              let place = currentVideoTime?.seconds, place.isFinite else { return super.currentClipSource }
        return .film(session.clip(at: place, films: feedQueue.configuration.films))
    }

    // MARK: - Favorites

    override var isFavorite: Bool { feedQueue.current.map(isFavorite) ?? false }

    func isFavorite(_ slot: QueueSlot) -> Bool { favoritesManager.isFavoriteIdentifier(slot.identifier) }

    /// A favorite is a certain file of the item, which is known once the video has been looked up. One can always be
    /// removed.
    func canToggleFavorite(_ slot: QueueSlot) -> Bool { slot.video != nil || isFavorite(slot) }

    /// Saves the very file and start position on screen. A favorite can be removed even if its video does not load.
    override func toggleFavorite() {
        guard let slot = feedQueue.current else { return }
        let stored = favoritesManager.favorites.first { $0.identifier == slot.identifier }
        guard let video = stored ?? slot.video else { return }
        Logger.metadata.info("Toggling favorite status for video: \(video.identifier)")
        favoritesManager.toggleFavorite(video)
        objectWillChange.send()
    }
}
