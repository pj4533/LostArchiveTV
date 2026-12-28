//
//  ListFeedViewModel.swift
//  LostArchiveTV
//

import AVFoundation
import Combine
import OSLog
import SwiftUI

/// A player for a list the user picked a video from. The list keeps its order, and no entry is ever left out.
///
/// Loading and playing happen only between `play(at:)` and `close()`. Whatever is still on its way when the player is
/// closed can neither start playing nor show up under another title.
@MainActor
class ListFeedViewModel: QueueFeedViewModel {
    let source: ListFeedSource
    /// Gives the video of a row a head start before it is tapped.
    let rows: RowPreparer

    /// - Parameters:
    ///   - feedName: names the feed in log lines.
    ///   - configuration: tests use shorter waits.
    init(feedName: String, source: ListFeedSource, favoritesManager: FavoritesManager,
         configuration: PlaybackQueue.Configuration = .init(), connectivity: AsyncStream<NetworkConditions>? = nil,
         resolve: @escaping PlaybackQueue.Resolver) {
        self.source = source
        let rows = RowPreparer(lookUp: resolve, films: configuration.films)
        if let shapes = configuration.shapes { rows.shapes = shapes }
        self.rows = rows
        var configuration = configuration
        configuration.feedName = feedName
        super.init(favoritesManager: favoritesManager,
                   queue: PlaybackQueue(source: source, configuration: configuration, connectivity: connectivity,
                                        resolve: { try await rows.resolve($0) }))
        rows.conditions = { [weak queue = feedQueue] in queue?.network ?? NetworkConditions(isSatisfied: false) }
        feedQueue.prepared = { [weak rows] in rows?.take($0) }
        rows.place = { [weak source] in source?.index(of: $0) }
        rows.following = { [weak source] in source?.entries(after: $0, count: $1) ?? [] }
        feedQueue.$health
            .filter { $0 == .offline }
            .sink { [weak rows] _ in rows?.clear() }
            .store(in: &feedSubscriptions)
    }

    func play(at index: Int) {
        guard let position = source.position(at: index) else { return }
        rows.open(position.identifier)
        feedQueue.setPaused(false, reason: .hidden)
        feedQueue.start(at: position)
    }

    /// The player is on its way off the screen: silence at once, while the last picture stays until it is gone.
    func leave() { feedQueue.setPaused(true, reason: .hidden) }

    /// Ends all loading and lets go of every player.
    func close() {
        // The next and previous ones have a player, and may have all they need
        for slot in feedQueue.allSlots where slot.isReady && !slot.isVisited { feedQueue.park(slot) }
        rows.takeBack(feedQueue.allSlots)
        feedQueue.endSession()
        feedQueue.setPaused(false, reason: .trim)
        feedQueue.setPaused(false, reason: .hidden)
        rows.isSuspended = false
    }

    override func scenePhaseDidChange(_ phase: ScenePhase) {
        super.scenePhaseDidChange(phase)
        // The system closes the connections of an app that it suspends
        if phase == .background { rows.clear() } else if phase == .active { rows.refresh() }
    }
}
