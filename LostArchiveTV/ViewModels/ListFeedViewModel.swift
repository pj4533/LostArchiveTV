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

    /// - Parameters:
    ///   - feedName: names the feed in log lines.
    ///   - configuration: tests use shorter waits.
    init(feedName: String, source: ListFeedSource, favoritesManager: FavoritesManager,
         configuration: PlaybackQueue.Configuration = .init(), connectivity: AsyncStream<NetworkConditions>? = nil,
         resolve: @escaping PlaybackQueue.Resolver) {
        self.source = source
        var configuration = configuration
        configuration.feedName = feedName
        super.init(favoritesManager: favoritesManager,
                   queue: PlaybackQueue(source: source, configuration: configuration, connectivity: connectivity, resolve: resolve))
    }

    func play(at index: Int) {
        guard let position = source.position(at: index) else { return }
        feedQueue.setPaused(false, reason: .hidden)
        feedQueue.start(at: position)
    }

    /// The player is on its way off the screen: silence at once, while the last picture stays until it is gone.
    func leave() { feedQueue.setPaused(true, reason: .hidden) }

    /// Ends all loading and lets go of every player.
    func close() {
        feedQueue.endSession()
        feedQueue.setPaused(false, reason: .trim)
        feedQueue.setPaused(false, reason: .hidden)
    }
}
