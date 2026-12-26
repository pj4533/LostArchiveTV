//
//  HomeFeedTests.swift
//  LostArchiveTVTests
//
//  The home feed on top of its queue: what is on screen, who may play, and what a changed setting does.
//

import AVFoundation
import Combine
import Foundation
import SwiftUI
import Testing
@testable import LATV

struct HomeFeedPoolTests {
    private let pool = HomeFeedPool(presetID: "a", collections: ["avgeeks"], identifiers: ["x", "y"])

    @Test
    func sameSettings_changeNothing() {
        #expect(pool.change(from: pool) == .none)
    }

    @Test
    func savingOneMoreVideo_changesNothing() {
        var new = pool
        new.identifiers.insert("z")
        #expect(new.change(from: pool) == .none)
    }

    @Test
    func removedVideo_isNamed() {
        var new = pool
        new.identifiers.remove("x")
        #expect(new.change(from: pool) == .removed(["x"]))
    }

    @Test
    func otherPreset_otherCollections_otherStart_replaceTheFeed() {
        var preset = pool, collections = pool, start = pool
        preset.presetID = "b"
        collections.collections.insert("prelinger")
        start.startsAtBeginning = true
        for new in [preset, collections, start] { #expect(new.change(from: pool) == .replaced) }
    }

    @Test
    func firstVideoOfAnEmptyPreset_replacesTheFeed() {
        let empty = HomeFeedPool(presetID: "a")
        var new = empty
        new.identifiers = ["x"]
        #expect(new.change(from: empty) == .replaced)
        #expect(empty.change(from: new) == .replaced)
    }

    @Test
    func savingASetting_isNoticed() throws {
        let defaults = try TestDefaults.scratch()
        var count = 0
        let subscription = HomeFeedPool.settingsChanges(in: defaults).sink { count += 1 }
        let before = count
        defaults.set(Data([1]), forKey: "FeedPresets")
        defaults.set(false, forKey: "UseDefaultCollections")
        defaults.set(["avgeeks"], forKey: "EnabledCollections")
        defaults.set(true, forKey: "AlwaysStartVideosAtBeginning")
        #expect(count >= before + 4)
        subscription.cancel()
    }
}

struct PagerPhysicsTests {
    @Test(arguments: [
        (-300.0, 0.0, PlaybackQueue.Direction.forward as PlaybackQueue.Direction?),  // slow, far
        (300, 0, .backward),
        (-20, -900, .forward),  // short flick
        (20, 900, .backward),
        (-60, 0, nil),  // slow, short
        (-300, 900, nil),  // dragged up, flicked back down
        (300, -900, nil),
    ])
    func finger_decidesWhereToGo(distance: Double, speed: Double, expected: PlaybackQueue.Direction?) {
        #expect(PagerPhysics.direction(distance: distance, speed: speed, height: 850) == expected)
    }

    @Test
    func onlyADragThatMovesThePage_holdsTheOrderOfTheVideos() {
        #expect(PagerDrag.holdsPage(.moving(start: 0, origin: 8)))
        #expect(!PagerDrag.holdsPage(.ignored) && !PagerDrag.holdsPage(nil))
    }

    @Test
    func pageFollowsTheFinger_andGivesOnlyALittleAtTheEnds() {
        #expect(PagerPhysics.limited(4.6, lowest: 4, highest: 6) == 4.6)
        #expect(PagerPhysics.limited(3.9, lowest: 4, highest: 6) == 3.975)
        #expect(PagerPhysics.limited(9, lowest: 4, highest: 6) == 6.08)
    }
}

extension QueueSuites {
@MainActor
@Suite(.serialized)
struct HomeFeedTests {
    private func makeModel(_ entries: [String: Library.Entry] = [:], first: [String] = []) async throws -> VideoPlayerViewModel {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), entries)
        return VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(first: first), library))
    }

    @Test
    func firstVideo_endsTheLoadingScreen_andPlays() async throws {
        let model = try await makeModel()
        #expect(model.isInitializing)
        await eventually("playing") { !model.isInitializing && model.player != nil && model.feedQueue.isPlayingCurrent }
        #expect(model.currentIdentifier == model.feedQueue.current?.identifier)
        #expect(model.currentVideoURL == model.feedQueue.current?.video?.videoURL)
        model.feedQueue.endSession()
    }

    @Test
    func swipe_changesTheVideo_andLeavesTheOldPlayerIntact() async throws {
        let model = try await makeModel()
        let queue = model.feedQueue
        await eventually("both ready") { queue.current?.isReady == true && queue.next?.isReady == true }
        let old = try #require(queue.current?.player)
        queue.advance()
        #expect(model.currentIdentifier == queue.current?.identifier)
        #expect(model.player === queue.current?.player && model.player !== old)
        #expect(old.currentItem != nil && old.rate == 0 && old.isMuted)
        queue.goBack()
        #expect(model.player === old && old.isMuted == false)
        queue.endSession()
    }

    @Test
    func videoThatIsNotLoaded_showsItsOwnTitle_andNeverTheOldPicture() async throws {
        let model = try await makeModel(["v1": .never, "v2": .never, "v3": .never, "v4": .never, "v5": .never, "v6": .never])
        let queue = model.feedQueue
        await eventually("started") { queue.current?.isReady == true && queue.next != nil }
        queue.advance()
        #expect(queue.current?.isReady == false)
        #expect(model.player == nil && model.currentVideoURL == nil)
        #expect(model.currentIdentifier == queue.current?.identifier && model.currentTitle == queue.current?.identifier)
        // Neither may start or crash anything
        model.setTemporaryPlaybackRate(rate: 2)
        model.restartVideo()
        model.toggleFavorite()
        #expect(!model.isFavorite)
        queue.endSession()
    }

    @Test
    func trimming_startsOnlyWithALoadedVideo() async throws {
        let model = try await makeModel(["v1": .never, "v2": .never, "v3": .never, "v4": .never, "v5": .never, "v6": .never])
        let queue = model.feedQueue
        await eventually("playing") { queue.current?.player?.timeControlStatus == .playing && queue.next != nil }
        let start = try #require(model.beginTrimming())
        #expect(abs(start.duration.seconds - 30) < 0.5 && start.time.isNumeric && !queue.isPlayingCurrent)
        queue.advance()
        #expect(queue.current?.isReady == false && model.beginTrimming() == nil)
        #expect(queue.wantsPlayback, "it still starts by itself")
        queue.endSession()
    }

    @Test
    func thumbnails_canBeCounted_withoutADuration() {
        #expect([Double.nan, .infinity, 0, 100, 1e300].map(VideoTrimViewModel.thumbnailCount) == [10, 10, 10, 20, 30])
    }

    @Test
    func trimming_pausesTheFeed_untilItEnds_whateverElseHappens() async throws {
        let model = try await makeModel()
        await playsSteadily(model.feedQueue)
        model.feedQueue.setPaused(true, reason: .trim)
        #expect(!model.feedQueue.isPlayingCurrent)
        model.setHidden(true)
        model.feedQueue.setPaused(false, reason: .trim)
        #expect(!model.feedQueue.isPlayingCurrent, "still behind another tab")
        model.setHidden(false)
        #expect(model.feedQueue.isPlayingCurrent)
        model.feedQueue.endSession()
    }

    @Test
    func videoPausedByTheUser_staysPaused_afterTheAppWasAway() async throws {
        let model = try await makeModel()
        await playsSteadily(model.feedQueue)
        // Like the system controls, which do not tell the app
        model.player?.pause()
        model.scenePhaseDidChange(.inactive)
        model.scenePhaseDidChange(.background)
        model.scenePhaseDidChange(.active)
        await always("paused", for: 0.4) { !model.feedQueue.isPlayingCurrent }
        model.feedQueue.advance()
        await eventually("the next one plays") { model.feedQueue.isPlayingCurrent }
        model.feedQueue.endSession()
    }

    @Test
    func videoThatPlayed_plays_afterTheAppWasAway() async throws {
        let model = try await makeModel()
        await eventually("playing") { model.feedQueue.current?.player?.timeControlStatus == .playing }
        model.scenePhaseDidChange(.inactive)
        model.scenePhaseDidChange(.background)
        #expect(!model.feedQueue.isPlayingCurrent)
        model.scenePhaseDidChange(.active)
        await eventually("playing again") { model.feedQueue.isPlayingCurrent }
        model.feedQueue.endSession()
    }

    @Test
    func otherPreset_keepsTheCurrentVideo_andReplacesTheNextOnes() async throws {
        let model = try await makeModel()
        let queue = model.feedQueue
        await eventually("ready") { queue.current != nil && queue.readyAhead(2) }
        let current = queue.current
        let coming = Set(queue.ahead.map(\.id))
        var pool = HomeFeedPool.current()
        pool.presetID = "another"
        model.applySettings(pool)
        await eventually("others are coming") { coming.isDisjoint(with: queue.ahead.map(\.id)) && queue.readyAhead(1) }
        #expect(queue.current === current)
        queue.endSession()
    }

    /// Issue #163
    @Test
    func homeFeed_isReleased_afterPlaying() async throws {
        weak var released: VideoPlayerViewModel?
        do {
            let model = try await makeModel()
            released = model
            await eventually("playing") { model.feedQueue.isPlayingCurrent && model.feedQueue.readyAhead(1) }
            model.feedQueue.advance()
            model.feedQueue.endSession()
        }
        await eventually("released") { released == nil }
    }

    /// A home feed that offers only these videos. The one named "gone" was removed from the Archive.
    private func makeModel(offering names: [String]) async throws -> VideoPlayerViewModel {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["gone": .fails(.itemIsDark)])
        let source = RandomFeedSource(retryDelay: 0.05) { count, _, _ in
            (0..<count).map { ArchiveIdentifier(identifier: names[$0 % names.count], collection: "test") }
        }
        return VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(source, library))
    }

    /// Issue #202: this said that the Internet Archive was not responding.
    @Test
    func presetWithOnlyARemovedVideo_saysSo_untilAnotherPresetIsChosen() async throws {
        let model = try await makeModel(offering: ["gone"])
        let gone = HomeFeedPool(presetID: "test", identifiers: ["gone"])
        // The model reads the stored settings once more after it was made, so keep this preset chosen
        @MainActor func saysSo() -> Bool {
            model.applySettings(gone)
            return model.errorMessage?.contains("no longer available") == true
        }
        await eventually("says so") { saysSo() }
        #expect(!model.isInitializing && model.feedQueue.current == nil)
        // The proof comes sooner than that second reading
        try await Task.sleep(for: .seconds(1))
        await eventually("says so with these settings") { saysSo() }
        await always("stays", for: 1.5) { saysSo() }

        // "Try Again" goes back to the loading screen, and then it says so again
        model.retry()
        #expect(model.errorMessage == nil && model.isInitializing)
        await eventually("says it again") { saysSo() }

        // Another preset ends the message at once
        model.applySettings(HomeFeedPool(presetID: "other", collections: ["test"]))
        #expect(model.errorMessage == nil && model.isInitializing)
        await always("no old message", for: 1.5) { model.errorMessage == nil }
        model.feedQueue.endSession()
    }

    /// Set aside is no proof, but for this preset it comes to the same.
    @Test
    func presetOfSetAsideVideos_saysItsVideosAreGone() async throws {
        let odd = Library.Entry.plays([try QueueTestClips.file("h264-444")])
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["odd": odd, "mov": .fails(.needs(.method([.packagedCopy])))])
        let source = RandomFeedSource(retryDelay: 0.05) { count, _, _ in await identifiers((0..<count).map { $0 % 2 == 0 ? "odd" : "mov" }) }
        let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(source, library))
        let pool = HomeFeedPool(presetID: "test", identifiers: ["odd", "mov"])
        await eventually("says so") {
            model.applySettings(pool)
            return model.errorMessage?.contains("no longer available") == true
        }
        #expect(!model.isInitializing && model.feedQueue.unplayable.count == 2)
        model.feedQueue.endSession()
    }

    @Test
    func presetWithARemovedVideo_andAnotherOne_playsTheOther() async throws {
        let model = try await makeModel(offering: ["gone", "fine"])
        model.applySettings(HomeFeedPool(presetID: "test", identifiers: ["gone", "fine"]))
        await eventually("plays") { model.feedQueue.isPlayingCurrent }
        #expect(model.currentIdentifier == "fine" && model.errorMessage == nil && !model.isInitializing)
        model.feedQueue.endSession()
    }

    /// Issue #161: the video used to stay paused after its preset was chosen.
    @Test
    func savingToAPreset_pausesTheVideo_andGoesOnWithTheSameOne() async throws {
        let model = try await makeModel()
        await playsSteadily(model.feedQueue)
        let current = model.feedQueue.current
        await model.saveIdentifier()
        #expect(model.isShowingPresetSelection && model.presetSelectionData?.identifier == current?.identifier)
        #expect(!model.feedQueue.isPlayingCurrent)
        model.isShowingPresetSelection = false
        await model.resumePlayback() // What the closing sheet does
        #expect(model.feedQueue.isPlayingCurrent && model.feedQueue.current === current)
        model.feedQueue.endSession()
    }

    /// Issue #166: the buttons that VoiceOver offers instead of swiping.
    @Test
    func nextAndPreviousButtons_moveLikeASwipe() async throws {
        let model = try await makeModel()
        let queue = model.feedQueue
        await eventually("ready") { queue.isPlayingCurrent && queue.next?.isReady == true }
        let first = queue.current
        model.showPreviousVideo()
        #expect(queue.current === first, "there is none before the first")
        model.setTemporaryPlaybackRate(rate: 2)
        model.showNextVideo()
        #expect(queue.current !== first && queue.isPlayingCurrent)
        #expect(model.currentIdentifier == queue.current?.identifier)
        model.showPreviousVideo()
        #expect(queue.current === first && queue.isPlayingCurrent)
        await eventually("normal speed") { queue.current?.player?.rate == 1 }
        queue.endSession()
    }

    @Test
    func stateOfTheVideo_isSpoken() {
        func state(_ slot: QueueSlot.State, playing: Bool = false, offline: Bool = false) -> String {
            VideoAccessibility.state(of: slot, isPlaying: playing, isOffline: offline)
        }
        #expect(state(.ready, playing: true, offline: true) == "Playing")
        #expect(state(.ready) == "Paused")
        #expect([.idle, .resolving, .buffering, .waiting].map { state($0) } == Array(repeating: "Loading", count: 4))
        #expect(state(.buffering, offline: true) == "No internet connection")
        if let proof = Proof.from(metadata: MetadataEvidence(answers: [.dark])) {
            #expect(state(.unavailable(proof), playing: true) == "Not available")
        }
        #expect(state(.setAside(.method([.packagedCopy])), playing: true) == "Not available")
    }

    /// Issue #77: the settings on the error screen are the way out of a preset without a playable video.
    @Test
    func otherPreset_endsTheErrorScreen() async throws {
        let stuck = Dictionary(uniqueKeysWithValues: (0..<24).map { ("v\($0)", Library.Entry.never) })
        let model = try await makeModel(stuck)
        model.errorMessage = "The Internet Archive is not responding. Still trying to load a video."
        await always("stuck", for: 0.3) { model.feedQueue.current == nil && model.errorMessage != nil }
        var pool = HomeFeedPool.current()
        for round in 0..<3 where model.feedQueue.current == nil {
            pool.presetID = "another \(round)"
            model.applySettings(pool)
            try await Task.sleep(for: .milliseconds(300))
        }
        await eventually("plays") { model.feedQueue.isPlayingCurrent }
        #expect(model.errorMessage == nil && !model.isInitializing)
        // As the settings do while they are open
        await model.pausePlayback()
        #expect(!model.feedQueue.isPlayingCurrent)
        await model.resumePlayback()
        #expect(model.feedQueue.isPlayingCurrent)
        model.feedQueue.endSession()
    }

    @Test
    func pages_keepTheirPlace_whileTheUserMovesOn() async throws {
        let model = try await makeModel()
        let queue = model.feedQueue
        await eventually("ready") { queue.current != nil && queue.readyAhead(3) }
        func places() -> [UUID: Int] { Dictionary(uniqueKeysWithValues: queue.deck.pages.map { ($0.id, $0.place) }) }
        var before = places()
        #expect(queue.deck.place == 0 && before.count == 4)
        for direction in [1, 1, 1, -1, -1, 1] {
            let place = queue.deck.place
            if direction > 0 { queue.advance() } else { queue.goBack() }
            #expect(queue.deck.place == place + direction)
            #expect(queue.deck.pages.first { $0.place == queue.deck.place }?.slot === queue.current)
            let now = places()
            for (id, place) in now { if let old = before[id] { #expect(old == place) } }
            before = now
        }
        queue.endSession()
    }

    /// Every asset holds what was downloaded. A long session used to grow by about 20 MB with each video.
    @Test
    func longRun_keepsTheDataOfTheNearestVideosOnly_andStillGoesBack() async throws {
        let model = try await makeModel()
        let queue = model.feedQueue
        for _ in 0..<16 {
            await eventually("ready") { queue.current != nil && queue.next?.isReady == true }
            queue.advance()
        }
        await eventually("released") { queue.behind.filter(\.holdsData).count <= queue.configuration.primeDepth }
        let first = try #require(queue.behind.first)
        #expect(!first.holdsData && first.video != nil && first.player == nil)
        for _ in 0..<16 {
            queue.goBack()
            await eventually("ready again") { queue.current?.isReady == true }
        }
        #expect(queue.current === first && queue.isPlayingCurrent)
        // Right after the landing, so not yet when the video was ready before it
        await eventually("released again") { queue.ahead.filter(\.holdsData).count <= queue.configuration.primeDepth }
        queue.endSession()
    }

    /// Somebody is looking at the loading screen, so the first video that has loaded is shown, wherever it was in the queue.
    @Test
    func launch_doesNotWaitForSlowLookups() async throws {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.slowAfter = 10
        configuration.lookupDeadline = 10
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["v0": .never, "v1": .never, "v2": .never])
        let queue = makeQueue(countingSource(), library, configuration)
        queue.start()
        await eventually("starts", within: 2) { queue.isPlayingCurrent }
        #expect(!["v0", "v1", "v2"].contains(queue.current?.identifier))
        #expect(["v0", "v1", "v2"].allSatisfy { name in queue.ahead.contains { $0.identifier == name } }, "not dropped")
        queue.endSession()
    }
}
}
