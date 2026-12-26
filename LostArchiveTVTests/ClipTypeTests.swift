//
//  ClipTypeTests.swift
//  LostArchiveTVTests
//
//  One test for every kind of file that gave trouble. docs/clip_types.md says where each comes from, and how to add one.
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

extension SideBySideSuites {
@MainActor
struct ClipTypeTests {
    /// A list whose second entry is the clip in question. The others are ordinary.
    fileprivate func queue(_ clip: String, from server: TestVideoServer, _ behaviour: String, start: Double, seconds: Double? = nil,
                           _ change: (inout PlaybackQueue.Configuration) -> Void = { _ in }) async throws -> PlaybackQueue {
        let url = try server.url(behaviour, "\(clip).mp4")
        let entry = seconds.map { Library.Entry.film(url, seconds: $0) } ?? .plays([url])
        let library = Library(good: try QueueTestClips.file("ordinary"), ["odd": entry], startPosition: start)
        var configuration = PlaybackQueue.Configuration.quick
        configuration.slowAfter = 20
        change(&configuration)
        return makeQueue(ListFeedSource(items: { identifiers(["a", "odd"] + (0..<20).map { "b\($0)" }) }), library, configuration)
    }

    /// Whether the player has a picture for the place where it stands.
    fileprivate static func hasPicture(_ slot: QueueSlot, within seconds: Double) async -> Bool {
        guard let item = slot.player?.currentItem else { return false }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        defer { item.remove(output) }
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) != nil { return true }
            try? await Task.sleep(for: .milliseconds(10))
        } while Date() < deadline
        return false
    }

    /// The index of a long film is large, and the player is silent while it loads. Real: `The_Amazing_Transparent_Man`.
    @Test
    func longFilm_isNotStartedOver_whileItsIndexLoads() async throws {
        let server = try await TestVideoServer.start(serving: try QueueTestClips.file("large-index"))
        defer { server.stop() }
        // The index ends at byte 22803. At this pace it takes as long as a real one of 0.6 MB at 280 kB a second.
        let queue = try await queue("large-index", from: server, "begins-10000-23000", start: 0, seconds: 2700) {
            // Opening takes 2.3 seconds
            $0.stallDeadline = 1
            $0.directStallDeadline = 5
        }
        queue.start()
        await eventually("ready") { queue.next?.isReady == true }
        #expect(queue.next?.attempts == 0)
        queue.endSession()
    }

    /// With keyframes at the usual distance the video still starts near the chosen place.
    @Test
    func ordinaryKeyframes_keepTheStartNearTheChosenPlace() async throws {
        let server = try await TestVideoServer.start(serving: try QueueTestClips.file("ordinary"))
        defer { server.stop() }
        let queue = try await queue("ordinary", from: server, "ok", start: 25)
        queue.start()
        await eventually("ready") { queue.next?.isReady == true }
        let time = queue.next?.lastReading?.time ?? 0
        #expect(time > 19.9 && time < 28.1, "\(time)")
        queue.endSession()
    }

    /// All pictures come first in the file, then all sound. Real: `WizardOfOzX264`, `wonderful_world_2`.
    @Test(arguments: ["ordinary", "sound-apart"])
    func soundFarFromThePicture_isNotStartedOver(clip: String) async throws {
        let server = try await TestVideoServer.start(serving: try QueueTestClips.file(clip))
        defer { server.stop() }
        let queue = try await queue(clip, from: server, "paced-8000", start: 5) {
            $0.stallDeadline = 3
            $0.directStallDeadline = 3
        }
        let began = ProcessInfo.processInfo.systemUptime
        queue.start()
        await eventually("ready", within: 25) { queue.next?.isReady == true }
        print("CLIP \(clip) ready after \(ProcessInfo.processInfo.systemUptime - began)")
        #expect(queue.next?.attempts == 0)
        queue.endSession()
    }

    /// iOS has no decoder for these. HEVC marked `hev1`: `vintage-vhs-the-nfl-tv-follies-starring-jonathan-winters`. H.264 with
    /// colours in full size (4:4:4), which AVFoundation even calls decodable: `tera200211`.
    @Test(arguments: ["hevc-hev1", "h264-444"])
    func kindsWithoutADecoder_areSetAside(clip: String) async throws {
        let server = try await TestVideoServer.start(serving: try QueueTestClips.file(clip))
        defer { server.stop() }
        let queue = try await queue(clip, from: server, "ok", start: 10)
        queue.start()
        await eventually("noticed") { queue.next?.isUnavailable == true }
        #expect(queue.next?.isSetAside == true, "no proof: another way may play them")
        queue.endSession()
    }

    /// Looking for the first picture must not disturb a seek. One that never calls back leaves the trim screen waiting.
    @Test
    func seekWhileThePictureIsLookedFor_alwaysCallsBack() async throws {
        var finished = 0
        for round in 0..<30 {
            let item = AVPlayerItem(asset: AVURLAsset(url: try QueueTestClips.file("ordinary")))
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            var isOpen = false
            let observer = PlayerItemObserver(item: item, start: 0) { event in
                if case .changed(let snapshot) = event, snapshot.status == .readyToPlay { isOpen = true }
            }
            var ownEnded = false
            observer.seek(to: 3, toleranceBefore: .positiveInfinity, toleranceAfter: .zero) { _ in ownEnded = true }
            await eventually("open") { isOpen }
            await eventually("own seek ended", within: 2) { ownEnded }
            try await Task.sleep(for: .milliseconds(round))
            let before = finished
            observer.handOver()
            player.seek(to: CMTime(seconds: 7, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { finished += 1 } }
            }
            await eventually("called back", within: 2) { finished > before }
            observer.invalidate()
            player.replaceCurrentItem(with: nil)
        }
        #expect(finished == 30)
    }
}
}

extension QueueSuites {
/// Kinds of clips that have to be ready, with a picture, at once.
@MainActor
@Suite(.serialized)
struct PrimedClipTypeTests {
    private let base = SideBySideSuites.ClipTypeTests()

    /// The first picture after the start is the only one that can be decoded by itself. Real: `suikoden-ds`, 14 seconds apart.
    @Test(arguments: [20000, 8000])
    func rareKeyframes_areReadyOnlyWithAPicture(pace: Int) async throws {
        let server = try await TestVideoServer.start(serving: try QueueTestClips.file("one-keyframe"))
        defer { server.stop() }
        let queue = try await base.queue("one-keyframe", from: server, "paced-\(pace)", start: 25) { $0.stallDeadline = 5 }
        queue.start()
        await eventually("ready") { queue.next?.isReady == true }
        let odd = try #require(queue.next)
        #expect(await SideBySideSuites.ClipTypeTests.hasPicture(odd, within: 0.2))
        let time = odd.lastReading?.time ?? 99
        #expect(time < 1, "\(time), but the only keyframe is at the beginning")
        #expect(odd.attempts == 0)
        queue.endSession()
    }

    /// The index promises more than there is. Real: `lets_talk_robotics_1998`.
    @Test
    func uploadThatBrokeOff_startsAtItsBeginning_andIsNeverReadyWithoutAPicture() async throws {
        let server = try await TestVideoServer.start(serving: try QueueTestClips.file("cut-off"))
        defer { server.stop() }
        let queue = try await base.queue("cut-off", from: server, "ok", start: 30)
        queue.start()
        await eventually("ready") { queue.next?.isReady == true }
        let odd = try #require(queue.next)
        #expect(await SideBySideSuites.ClipTypeTests.hasPicture(odd, within: 0.2))
        #expect((odd.lastReading?.time ?? 99) < 1)
        queue.endSession()
    }

    /// Unusual, but iOS plays them, so no check may throw them out. Real: `DressedToKill1946` (index at the end),
    /// `passenger_train` (MPEG-4 Part 2), `Rush_Countdown_1982` (Vorbis sound).
    @Test(arguments: [("ordinary", 25.0), ("index-at-end", 25), ("mpeg4-part2", 10), ("unknown-sound", 10)])
    func unusualKindsThatPlay(clip: String, start: Double) async throws {
        let server = try await TestVideoServer.start(serving: try QueueTestClips.file(clip))
        defer { server.stop() }
        let queue = try await base.queue(clip, from: server, "ok", start: start)
        queue.start()
        await eventually("ready", within: 5) { queue.next?.isReady == true }
        let odd = try #require(queue.next)
        #expect(odd.attempts == 0)
        #expect(await SideBySideSuites.ClipTypeTests.hasPicture(odd, within: 0.2))
        queue.endSession()
    }

    /// The primed data begins at the keyframe. A player that starts a fraction of a millisecond before it needs the ten
    /// seconds from the keyframe before, which nobody has loaded. Real: `railroadin_1929`.
    @Test
    func unevenKeyframes_primedVideoStartsFromWhatItHas() async throws {
        let server = try await TestVideoServer.start(serving: try QueueTestClips.file("uneven-keyframes"))
        defer { server.stop() }
        let library = Library(good: try QueueTestClips.file("ordinary"), ["odd": .plays([try server.url("paced-8000", "odd.mp4")])], startPosition: 22)
        var configuration = PlaybackQueue.Configuration.quick
        configuration.lookahead = 1
        configuration.slowAfter = 20
        configuration.stallDeadline = 10
        let queue = makeQueue(ListFeedSource(items: { identifiers(["a", "b", "c", "e", "f", "odd"] + (0..<30).map { "d\($0)" }) }), library, configuration)
        queue.start()
        let odd = try #require(queue.ahead.first { $0.identifier == "odd" })
        await eventually("primed") { odd.isPrimed && odd.player == nil }
        let place = try #require(odd.primedTime)
        #expect(abs(place - 20.802493) < 0.001, "\(place)")
        for _ in 0..<4 { queue.advance() }
        await eventually("ready from what it has", within: 0.6) { odd.isReady }
        #expect((odd.lastReading?.time ?? 0) >= place)
        queue.endSession()
    }

    /// The same for a video that is primed: what is released has to have shown a picture.
    @Test(arguments: ["cut-off", "one-keyframe"])
    func primedVideo_hasShownAPicture(clip: String) async throws {
        let server = try await TestVideoServer.start(serving: try QueueTestClips.file(clip))
        defer { server.stop() }
        let library = Library(good: try QueueTestClips.file("ordinary"), ["odd": .plays([try server.url("ok")])], startPosition: 30)
        let source = ListFeedSource(items: { identifiers((0..<6).map { "a\($0)" } + ["odd"] + (0..<20).map { "b\($0)" }) })
        let queue = makeQueue(source, library)
        queue.start()
        await eventually("primed") { queue.ahead.count > 5 && queue.ahead[5].isPrimed && queue.ahead[5].player == nil }
        let odd = queue.ahead[5]
        #expect(odd.identifier == "odd" && (odd.primedTime ?? 99) < 1, "\(odd.primedTime ?? 99)")
        for _ in 0..<6 { queue.advance() }
        #expect(queue.current === odd)
        await eventually("ready at once", within: 0.5) { odd.isReady }
        #expect(await SideBySideSuites.ClipTypeTests.hasPicture(odd, within: 0.2))
        queue.endSession()
    }
}
}
