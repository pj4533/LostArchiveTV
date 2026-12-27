//
//  StoredMemoryTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import os
import Testing
import UIKit
@testable import LATV

private let megabyte: Int64 = 1_000_000

extension QueueSuites {
/// What the videos of a queue hold together, with films from the byte store among them.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct StoredMemoryTests {
    /// A list in which every video is the same film under another name, from one server.
    @MainActor private struct Scene {
        let films: FilmScene
        let queue: PlaybackQueue
        let ledger: MemoryLedger
        var held: Int64 { queue.heldBytes(of: queue.allSlots) }
        /// Films in the stock that are loaded.
        var stock: [QueueSlot] { (queue.behind + queue.ahead).filter { !queue.liveIDs.contains($0.id) && $0.holdsData } }
        func end() { queue.endSession() }
    }

    /// 40 seconds of noise with 0.4 MB each: the first pieces of it are as large as those of a common video.
    private static let film = Task { try await noise(seconds: 40, bitrate: 3_200_000) }

    /// A film whose pictures need all of the bit rate.
    /// - Parameter sound: whose sound it gets. Otherwise its sound is silence.
    static func noise(seconds: Int, bitrate: Int, sound: URL? = nil) async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("noise-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4), size = (width: 640, height: 480)
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 20, AVVideoAverageBitRateKey: bitrate],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let grain = (0..<3_000_000).map { _ in UInt8.random(in: 0...255) }
        for frame in 0..<seconds * 10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            grain.withUnsafeBytes { bytes in
                let count = CVPixelBufferGetBytesPerRow(buffer) * size.height, start = frame * 7919 % (bytes.count - count)
                if let from = bytes.baseAddress { CVPixelBufferGetBaseAddress(buffer)?.copyMemory(from: from + start, byteCount: count) }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        // Files without sound are a kind of their own for AVPlayer
        let film = AVMutableComposition(), silence = try await QueueTestClips.shared.clip(seconds: Double(seconds)), sound = AVURLAsset(url: sound ?? silence)
        for (asset, kind) in [(AVURLAsset(url: url), AVMediaType.video), (sound, .audio)] {
            let track = try #require(try await asset.loadTracks(withMediaType: kind).first), range = try await track.load(.timeRange)
            try #require(film.addMutableTrack(withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid)).insertTimeRange(range, of: track, at: .zero)
        }
        let whole = url.deletingPathExtension().appendingPathExtension("whole.mp4")
        defer { try? FileManager.default.removeItem(at: whole) }
        let export = try #require(AVAssetExportSession(asset: film, presetName: AVAssetExportPresetPassthrough))
        export.shouldOptimizeForNetworkUse = true
        try await export.export(to: whole, as: .mp4)
        let data = try Data(contentsOf: whole)
        print("W4 clip: \(data.count) bytes in \(seconds) s")
        return data
    }

    /// - Parameters:
    ///   - budget: what exactly is free for videos.
    ///   - isLarge: the noise, also for those that are played directly. It has no sound.
    ///   - bitrate: what the metadata says.
    private func scene(_ method: PlaybackMethod = .indexed, budget: Int64, names: [String] = (0..<60).map { "film\($0)" },
                       isLarge: Bool = true, pace: Int? = nil, bitrate: Double? = nil, network: NetworkConditions = NetworkConditions(),
                       script: @escaping RangeServer.Script = { _ in .content },
                       configure: (inout PlaybackQueue.Configuration) -> Void = { _ in }) async throws -> Scene {
        // A plain file with sound for those that are played directly
        let data = !isLarge ? try Data(contentsOf: try await QueueTestClips.shared.clip(seconds: 30)) : try await Self.film.value
        let seconds = !isLarge ? 30.0 : 40
        let films = try await FilmScene(content: data, pace: pace, script: script)
        // The system opens only a few connections to one server, and each file keeps one for as long as it has a player
        var servers = [films.web]
        if method == .direct, isLarge { for _ in 0..<11 { servers.append(try await RangeServer(data, pace: pace)) } }
        let urls = try servers.map { try $0.url() }
        let ledger = MemoryLedger()
        ledger.rules = .init(deviceShare: 1, limitShare: 1, assumedLimitShare: 1, leastOther: 0, least: 1, most: .max, roomy: .max, step: 1, slack: 1)
        ledger.measure = { (budget, 0, nil) }
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.methods = [.direct, .indexed]
        configuration.mostBytes = nil
        configuration.ledger = ledger
        configuration.slowAfter = 10
        configuration.stallDeadline = 5
        configure(&configuration)
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: "\(data.count)", length: "\(bitrate.map { Double(data.count) * 8 / $0 } ?? seconds)")
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(network) }) { [servers] descriptor in
            let number = Int(descriptor.identifier.identifier.filter(\.isNumber)) ?? 0, url = urls[number % servers.count]
            let source = method == .direct ? PlaybackSource.direct(file: file, url: url, download: url)
                : .stored(file: file, method: method, mirrors: [url], download: url)
            let video = CachedVideo(identifier: descriptor.identifier.identifier, collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil),
                                    mp4File: file, videoURL: url, asset: source.asset, startPosition: 0, addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: [source])
        }
        queue.typicalBytes = 4 * megabyte
        return Scene(films: films, queue: queue, ledger: ledger)
    }

    // MARK: - The budget

    @Test func tenIndexedVideos_stayUnderTheBudget_andTheStoreUnderItsShare() async throws {
        let budget = 80 * megabyte, scene = try await scene(budget: budget)
        defer { scene.end() }
        let before = MemoryGauge.footprintMB
        scene.queue.start()
        var most: Int64 = 0, mostStored: Int64 = 0
        await eventually("ten films", within: 40) {
            most = max(most, scene.held + scene.films.films.storeBytes)
            return scene.queue.allSlots.filter { $0.isSwipeReady && $0.session?.heldBytes ?? 0 > 0 }.count >= 10
        }
        #expect(await scene.films.store.memory.limit == Int(budget / 4))
        await always("the budget holds", for: 4) {
            most = max(most, scene.held + scene.films.films.storeBytes)
            mostStored = max(mostStored, scene.films.films.storeBytes)
            return scene.held + scene.films.films.storeBytes <= budget / 4 * 5
        }
        #expect(mostStored > 0 && mostStored <= budget / 4)
        // What the store has is not there for the videos
        #expect(scene.ledger.bytes(for: scene.queue) < budget)
        let slots = scene.queue.allSlots.filter { $0.session != nil }
        print("W4 indexed: \(slots.count) films, held \(scene.held / megabyte), store \(scene.films.films.storeBytes / megabyte), most \(most / megabyte), footprint +\(MemoryGauge.footprintMB - before) MB")
    }

    /// What AVPlayer keeps of the pieces that it was given counts nowhere, so it has to be little. The same videos played directly
    /// are the measure: their data is in their assets.
    @Test func footprintOfTenFilms_isNoMoreThanThatOfTenFiles() async throws {
        var grown: [PlaybackMethod: Int] = [:]
        // The first queue of a process costs more than the later ones
        for (number, method) in [PlaybackMethod.indexed, .indexed, .direct].enumerated() {
            let scene = try await scene(method, budget: 400 * megabyte, pace: 1_500_000) { $0.primeDepth = 6; $0.primeOther = 2; $0.flickExtra = 0 }
            let before = MemoryGauge.footprintMB
            scene.queue.start()
            await eventually("two were seen") { scene.queue.current?.isReady == true && scene.queue.ahead.count > 6 }
            for _ in 0..<3 {
                await eventually("the next one", within: 20) { scene.queue.next?.isReady == true }
                scene.queue.advance()
            }
            await eventually("ten", within: 40) {
                scene.queue.allSlots.filter { $0.isSwipeReady }.count >= 10 && scene.queue.allSlots.allSatisfy { !$0.isLoading }
            }
            try await Task.sleep(for: .seconds(2))
            let footprint = MemoryGauge.footprintMB - before
            grown[method] = footprint
            print("W4 footprint \(number) \(method.rawValue): \(scene.queue.allSlots.filter(\.holdsData).count) held, \(scene.queue.allSlots.filter { $0.player != nil }.count) players, counted \(scene.held / megabyte) + store \(scene.films.films.storeBytes / megabyte), footprint +\(footprint) MB")
            scene.end()
            try await Task.sleep(for: .seconds(2))
        }
        #expect(try #require(grown[.indexed]) <= #require(grown[.direct]))
    }

    /// The first seconds of a film are made without a player, so every place for one can be taken by the videos next to the screen.
    @Test(arguments: [PlaybackMethod.indexed, .direct]) func storedStock_takesNoPlayerPlace(method: PlaybackMethod) async throws {
        let scene = try await scene(method, budget: 400 * megabyte, isLarge: false) { $0.mostPlayers = 4 }
        defer { scene.end() }
        scene.queue.start()
        await eventually("the nearest have players", within: 20) { scene.queue.current?.isReady == true && scene.queue.readyAhead(3) }
        guard method == .indexed else {
            return await always("no place for the others", for: 2) { scene.stock.isEmpty && scene.queue.playerCount <= 4 }
        }
        await eventually("the stock is there") {
            #expect(scene.queue.playerCount <= 4)
            return scene.queue.ahead.prefix(10).allSatisfy(\.isSwipeReady)
        }
        #expect(scene.stock.count >= 7 && scene.stock.allSatisfy { $0.player == nil && $0.picture != nil })
    }

    @Test func noSessionOutlivesItsSlots() async throws {
        let scene = try await scene(budget: 400 * megabyte, isLarge: false)
        scene.queue.start()
        await eventually("many films", within: 30) { scene.films.films.count >= 8 }
        // Some are ready, some have just begun
        for _ in 0..<4 { scene.queue.advance() }
        let sessions = scene.queue.allSlots.compactMap(\.session)
        #expect(sessions.allSatisfy { $0.owners == 1 })
        scene.end()
        #expect(scene.films.films.count == 0 && sessions.allSatisfy(\.isEnded))
        await FilmScene.eventually("the store has nothing") { await scene.films.store.memoryBytes == 0 }
    }

    /// Two places in a short list are one film. Its pieces are there once.
    @Test func filmInTwoPlaces_countsOnce() async throws {
        let scene = try await scene(budget: 400 * megabyte, names: ["odd", "even"])
        defer { scene.end() }
        scene.queue.start()
        await eventually("two places have the film") {
            let same = scene.queue.allSlots.filter { $0.identifier == "odd" && $0.isSwipeReady && $0.session?.heldBytes ?? 0 > 0 }
            return same.count >= 2 && scene.films.films.count == 2
        }
        #expect(scene.held == scene.films.films.heldBytes)
    }

    /// Heavy films are prepared like all others while their pieces fit. There used to be two of them in the stock, whatever the memory:
    /// in a feed with many of them the others waited with nothing loaded, and a run of flicks ended on a row of those.
    @Test func heavyFilms_fillTheStock_whileTheMemoryAllows() async throws {
        let scene = try await scene(budget: 800 * megabyte, bitrate: 5_000_000)
        defer { scene.end() }
        scene.queue.start()
        await eventually("more than two", within: 40) { scene.stock.filter(\.isPrimed).count >= 6 }
    }

    /// Nobody knows how large the first pieces of a heavy film are before they are here, so until then it counts by its bit rate, and
    /// only as many are begun as would fit with that.
    @Test func heavyFilms_countByTheirBitRate_untilTheirPiecesAreKnown() async throws {
        let budget = 80 * megabyte, scene = try await scene(budget: budget, pace: 2_000_000, bitrate: 12_000_000)
        defer { scene.end() }
        scene.queue.start()
        await eventually("a film is looked up") { scene.queue.ahead.first?.source != nil }
        // 16 seconds at 12 Mbit/s
        #expect(try scene.queue.expectedBytes(of: #require(scene.queue.ahead.first)) == 24 * megabyte)
        var most = 0
        await eventually("they are prepared all the same", within: 60) {
            most = max(most, scene.queue.allSlots.filter(\.isPreparing).count)
            return scene.stock.filter(\.isPrimed).count >= 5
        }
        // Four of them would be more than the whole budget, and the videos with a player have their part of it. Counted like any
        // other video, five were begun at once.
        #expect(most <= 3, "\(most) at a time")
    }

    /// While the user flicks, the stock reaches further, and two seconds later it does not. A film that was being prepared out there
    /// lost everything that had arrived for it, and began again when the next flick came.
    @Test func filmBeingPrepared_finishes_whenTheStockBecomesSmaller() async throws {
        // The server says nothing for a while, so that no film can be finished before the flicks are over
        let isSilent = OSAllocatedUnfairLock(initialState: false)
        let scene = try await scene(budget: 400 * megabyte, isLarge: false, script: { _ in isSilent.withLock { $0 } ? .silence : .content }) {
            $0.primeDepth = 5; $0.primeOther = 0; $0.flickExtra = 4; $0.roomyExtra = 0
        }
        defer { scene.end() }
        scene.queue.start()
        await eventually("the stock is there", within: 40) {
            scene.queue.current?.isReady == true && scene.queue.readyAhead(2) && scene.queue.ahead.prefix(5).allSatisfy(\.isSwipeReady)
        }
        #expect(scene.queue.ahead.dropFirst(5).allSatisfy { !$0.isPreparing && !$0.holdsData })

        isSilent.withLock { $0 = true }
        scene.queue.advance()
        scene.queue.advance()
        #expect(scene.queue.isFlicking)
        var begun: [QueueSlot] = []
        await eventually("films further away begin", within: 1.5) {
            begun = scene.queue.ahead.dropFirst(5).filter(\.isPreparing)
            return begun.count >= 2
        }
        await always("they go on after the flicks", for: 3) { begun.allSatisfy { $0.isPreparing || $0.isPrimed } }
        #expect(!scene.queue.isFlicking)
        isSilent.withLock { $0 = false }
        await eventually("and are there for the next flick", within: 40) { begun.allSatisfy(\.isPrimed) }
    }

    /// The pieces of a heavy film are large. How many are prepared beyond the videos that have a player is a matter of the memory, and
    /// where there is enough it is as many as of any other film.
    @Test func heavyFilms_areAsManyAsTheMemoryAllows() async throws {
        let roomy = try await scene(budget: 800 * megabyte, bitrate: 5_000_000)
        roomy.queue.start()
        await eventually("a whole stock", within: 40) { roomy.stock.filter(\.isPrimed).count >= 8 }
        #expect(roomy.held <= 800 * megabyte)
        roomy.end()

        // 25 MB each by their bit rate, before anybody knows better: the first to come are few
        let small = try await scene(budget: 60 * megabyte, bitrate: 20_000_000)
        defer { small.end() }
        small.queue.start()
        var most = 0
        await always("few at a time", for: 6) {
            most = max(most, small.queue.allSlots.filter { $0.isPreparing || $0.session != nil && !small.queue.liveIDs.contains($0.id) && !$0.isPrimed }.count)
            return most <= 2
        }
        await eventually("the nearest one", within: 20) { small.stock.contains(where: \.isPrimed) }
    }

    /// Without the switch they are files like any other.
    @Test func heavyFiles_areNotLimited() async throws {
        let scene = try await scene(.direct, budget: 800 * megabyte, isLarge: false, bitrate: 5_000_000)
        defer { scene.end() }
        scene.queue.start()
        await eventually("more than two", within: 30) { scene.stock.filter(\.isPrimed).count >= 5 }
    }

    // MARK: - Letting go

    /// After a warning the pieces are gone. Whoever waits without a player must not count as prepared until they are back.
    @Test func afterAMemoryWarning_nobodyIsPreparedInNameOnly() async throws {
        // Where data costs money the neighbours rest without a player
        let scene = try await scene(budget: 400 * megabyte, network: NetworkConditions(isExpensive: true)) { $0.dwellAfter = 0.3 }
        defer { scene.end() }
        scene.queue.start()
        await eventually("the next one rests") { scene.queue.next?.isPrimed == true && scene.queue.next?.player == nil }
        let next = try #require(scene.queue.next), session = try #require(next.session)
        await eventually("its assets are gone") { !session.hasPlayer }
        let requests = scene.films.web.requests.count

        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(scene.queue.memory == .tight)
        scene.films.films.memoryIsTight()
        await eventually("its pieces are gone") { session.heldBytes == 0 }

        await eventually("prepared again") { next.isPrimed && session.heldBytes > 0 && next.player == nil }
        #expect(next.session === session && next.attempts == 0)
        #expect(scene.films.web.requests.count >= requests)
    }

    // MARK: - The share of the store

    @Test func storeFollowsTheBudget() async throws {
        let scene = try await FilmScene(), ledger = MemoryLedger()
        var free = 100 * megabyte
        ledger.rules = .init(deviceShare: 1, limitShare: 1, assumedLimitShare: 1, leastOther: 0, least: 1, most: .max, step: 1, slack: 1)
        ledger.measure = { (free, 0, nil) }
        ledger.interval = 0
        ledger.count(scene.films)
        await FilmScene.eventually("a quarter") { await scene.store.memory.limit == 25_000_000 }
        free = 40 * megabyte
        _ = ledger.budget
        await FilmScene.eventually("a quarter of less") { await scene.store.memory.limit == 10_000_000 }
        let reservation = ledger.reserve(20 * megabyte, for: "converter")
        _ = ledger.budget
        await FilmScene.eventually("a quarter of what is left") { await scene.store.memory.limit == 5_000_000 }
        reservation.release()
    }
}
}
