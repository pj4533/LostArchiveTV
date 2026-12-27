//
//  IndexCauseQueueTests.swift
//  LostArchiveTVTests
//
//  The kinds of film that play better from their index, from the look into the file to the sound: the real probe, the real table and a
//  real queue. Each test runs with the switch of the kind on and off, because a test that passes with both says nothing about it.
//

import AVFoundation
import Foundation
import os
import Testing
@testable import LATV

extension QueueSuites {
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3)))
struct IndexCauseQueueTests {
    @MainActor private struct Scene {
        let films: FilmScene
        let queue: PlaybackQueue
        let server: TestVideoServer
        let kinds: KindCache
        let file: ArchiveFile
        var odd: QueueSlot? { queue.allSlots.first { $0.identifier == "odd" } }
        func end() {
            queue.endSession()
            server.stop()
        }
        /// As if the file had been looked at on an earlier day.
        func look() async throws {
            let stored = FilmSource(file: file, method: .indexed, mirrors: [try films.web.url()]).stored(identifier: "odd")
            await kinds.note(await MediaProbe().kind(of: file, stored: stored, store: RangeStore(throttle: ArchiveThrottle(), disk: nil)), of: stored)
        }
    }

    private nonisolated static let good = (1...30).map { "good\($0)" }

    private nonisolated static func isPlayer(_ request: RangeServer.Request) -> Bool { request.headers["user-agent"]?.contains("AppleCoreMedia") ?? false }

    /// A list in which the lookup of `odd` asks the real table, with what is known of the file by then.
    private func scene(_ films: FilmScene, _ causes: Set<MethodRouter.IndexedCause>, names: [String] = ["odd"] + good, start: Double = 0, seconds: Double? = nil,
                       others: [URL] = [], largeFrom: Int64 = 5_000_000, methods: Set<PlaybackMethod> = [.direct, .indexed],
                       configure: (inout PlaybackQueue.Configuration) -> Void = { _ in }) async throws -> Scene {
        let good = try await QueueTestClips.shared.clip(seconds: 30), server = try await TestVideoServer.start(serving: good), library = Library(good: good)
        let url = try films.web.url(), places = others + [url], permanent = url.deletingLastPathComponent().appending(path: "permanent.mp4")
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: seconds.map { "\($0)" })
        var settings = MethodRouter.Settings(methods: methods, indexed: causes)
        settings.indexedFromIndexBytes = largeFrom
        let kinds = KindCache(url: FileManager.default.temporaryDirectory.appending(path: "kinds-\(UUID().uuidString).json"), delay: 60)
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.methods = settings.methods
        // What was slow in the test before says nothing here
        configuration.servers = ServerRecord()
        configuration.probe = FilmProbe(kinds: kinds, store: films.store)
        configuration.stallDeadline = 30
        configuration.directStallDeadline = 30
        configure(&configuration)
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { [settings] descriptor in
            guard descriptor.identifier.identifier == "odd" else { return try await library.resolve(descriptor) }
            let stored = FilmSource(file: file, method: .indexed, mirrors: places).stored(identifier: "odd")
            let known = await kinds.kind(of: stored).map { [file.name: $0] } ?? [:]
            let sources = try VideoResolver.routed([file], direct: places.map { .direct(file: file, url: $0, download: permanent) }, settings: settings, kinds: known) { _ in (places, url) }
            let video = CachedVideo(identifier: "odd", collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: file, videoURL: url,
                                    asset: sources.first?.asset ?? ArchiveAddress.placeholderAsset, startPosition: start, addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: sources)
        }
        return Scene(films: films, queue: queue, server: server, kinds: kinds, file: file)
    }

    private static func time(of slot: QueueSlot?) -> Double { slot?.player?.currentTime().seconds ?? -1 }

    // MARK: - A large index

    /// 100 minutes. By their length the index has 5 MB, which is what the metadata lets one expect. It has 2 MB, and the server needs 13
    /// seconds for them, before which the file itself shows nothing.
    @Test(arguments: [true, false]) func largeIndex_isNotWaitedFor(isOn: Bool) async throws {
        let film = try await RepeatedFilm.long(), place = 4000.0
        let scene = try await scene(FilmScene(content: film.data, pace: 150_000), isOn ? [.largeIndex] : [], start: place, seconds: film.seconds)
        defer { scene.end() }
        scene.queue.start()
        let began = ProcessInfo.processInfo.systemUptime
        await eventually("moving", within: 60) { scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > place + 0.3 }
        let took = ProcessInfo.processInfo.systemUptime - began, odd = try #require(scene.queue.current)
        #expect(odd.source?.method == (isOn ? .indexed : .direct) && odd.attempts == 0)
        #expect(isOn ? took < 10 : took > 12, "\(took) s")
    }

    /// The same film as QuickTime, and with its index at the end. Nothing in the metadata tells, so the file is looked at. It comes after
    /// the first video, because nothing looks into files while that one loads.
    @Test(arguments: [("qt  ", false), ("qt  ", true), ("M4V ", true), ("isom", true)], [true, false])
    func largeIndex_isFoundInOtherContainers(film: (brand: String, isAtEnd: Bool), isOn: Bool) async throws {
        let made = try await RepeatedFilm(times: 1500, hasIndexAtEnd: film.isAtEnd), place = 4000.0
        var data = made.data
        let brand = try #require(data.range(of: Data("isom".utf8), in: 0..<64))
        data.replaceSubrange(brand, with: Data(film.brand.utf8))
        // The file itself comes slowly for the player and at once for the look, so that nothing depends on which of them is faster
        let films = try await FilmScene(content: data) { Self.isPlayer($0) ? .silence : .content }
        let scene = try await scene(films, isOn ? [.largeIndex] : [], names: ["a", "odd"] + Self.good, start: place, largeFrom: 1_000_000)
        defer { scene.end() }
        scene.queue.start()
        await eventually("looked at", within: 30) { scene.odd?.probe == .done && scene.queue.configuration.probe.isBusy == false }
        let odd = try #require(scene.odd)
        guard isOn else {
            #expect(odd.source?.method == .direct && !odd.isReady)
            return
        }
        await eventually("ready", within: 30) { odd.isReady }
        #expect(odd.source?.method == .indexed && odd.attempts == 0 && odd.failures.isEmpty)
        scene.queue.advance()
        await eventually("moving") { Self.time(of: odd) > place + 0.3 }
        let stored = FilmSource(file: scene.file, method: .indexed, mirrors: []).stored(identifier: "odd")
        #expect(await scene.kinds.kind(of: stored)?.container == (film.brand == "qt  " ? .quickTime : .mp4))
        #expect(odd.source?.needsPieces == false, "The file can be trimmed as it is")
    }

    /// The first film after the launch, and its first server hardly sends anything and answers after two seconds. Nothing is known about
    /// servers or the line then.
    @Test func firstFilm_onABadServer_isNotBlackForLong() async throws {
        let film = try await RepeatedFilm.long(), place = 4000.0
        let bad = try await RangeServer(film.data, delay: 2, pace: 60_000)
        let scene = try await scene(FilmScene(content: film.data, pace: 1_000_000), [.largeIndex], start: place, seconds: film.seconds, others: [bad.url()])
        defer { scene.end() }
        scene.queue.start()
        let began = ProcessInfo.processInfo.systemUptime
        await eventually("moving", within: 60) { scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > place + 0.3 }
        let took = ProcessInfo.processInfo.systemUptime - began
        #expect(took < 9, "\(took) s, and \(bad.requests.count) requests to the bad server")
        #expect(scene.queue.current?.source?.method == .indexed && scene.queue.current?.attempts == 0)
    }

    /// The rival asks another server for the same file and finds that nobody can show its picture. The first load would find the same, once
    /// its server has sent enough. It waited for that until its time was over, which looked like a server in trouble.
    @Test func fileWithoutAPicture_isNotAwaitedFromTheSlowServer() async throws {
        let films = try await FilmScene("hevc-hev1.mp4"), silent = try await RangeServer(Data(count: 10)) { _ in .silence }
        let scene = try await scene(films, [.relabelled], others: [silent.url()]) { $0.rivalAfter = 0.5 }
        defer { scene.end() }
        scene.queue.start()
        let began = ProcessInfo.processInfo.systemUptime
        // Without a look into the file, which would answer first here. It has no time for that while others near the screen load.
        await eventually("looked up") { scene.queue.current?.video != nil }
        scene.queue.current?.probe = .done
        await eventually("plays", within: 40) { scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > 0.3 }
        let odd = try #require(scene.queue.current)
        #expect(ProcessInfo.processInfo.systemUptime - began < 15)
        #expect(odd.source?.method == .indexed && odd.reasons.values.contains(.noPicture) && !odd.failures.values.contains(.timedOut), "\(odd.failures)")
    }

    // MARK: - Sound that the player leaves out

    /// Whether the player of a file has sound that it would play. It says nothing about the other kind.
    private func playsSound(_ slot: QueueSlot) async throws -> Bool {
        for track in try #require(slot.player?.currentItem).tracks where track.assetTrack?.mediaType == .audio {
            if try await track.assetTrack?.load(.isPlayable) == true { return true }
        }
        return false
    }

    /// MP3 in MP4. The film is known from an earlier look.
    @Test(arguments: [true, false]) func silentSound_isHeard(isOn: Bool) async throws {
        guard #available(iOS 27.0, *) else { return }
        let scene = try await scene(FilmScene("mp3-in-mp4.mp4"), isOn ? [.silentSound] : [])
        defer { scene.end() }
        try await scene.look()
        scene.queue.start()
        await eventually("moving") { scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > 0.3 }
        let odd = try #require(scene.queue.current)
        #expect(odd.source?.method == (isOn ? .indexed : .direct))
        guard isOn else {
            #expect(odd.source?.isSilent == true)
            #expect(try await !playsSound(odd))
            return
        }
        try await expectHeard(odd)
        #expect(odd.source?.needsPieces == true, "The trim screen must not get the silent file")

        // Away and back
        scene.queue.setInBackground(true)
        scene.films.films.suspend()
        try await Task.sleep(for: .seconds(1))
        await scene.films.films.resume()
        scene.queue.setInBackground(false)
        await eventually("goes on") { odd.isReady && scene.queue.isPlayingCurrent }
        try await expectHeard(odd)
        #expect(odd.attempts == 0)
    }

    @available(iOS 27.0, *)
    private func expectHeard(_ slot: QueueSlot, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let player = try #require(slot.player), listener = SoundListener(try #require(player.currentItem))
        await eventually("heard", within: 5, sourceLocation: sourceLocation) { listener.level > -40 }
        #expect(!player.isMuted && player.volume == 1 && player.rate > 0, sourceLocation: sourceLocation)
    }

    /// Nobody knew the file, so it plays as it is, without a sound. Nothing fails, and once the file was looked at, the sound comes. The
    /// picture goes on until then.
    @Test func silentSound_comesToAVideoThatPlaysAlready() async throws {
        guard #available(iOS 27.0, *) else { return }
        let films = try await FilmScene("mp3-in-mp4.mp4")
        let scene = try await scene(films, [.silentSound])
        defer { scene.end() }
        scene.queue.start()
        await eventually("moving, as the file") { scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > 0.1 }
        let odd = try #require(scene.queue.current)
        #expect(odd.source?.method == .direct)
        var gaps = 0
        await eventually("the film takes over") {
            if odd.player == nil || !odd.isReady && odd.source?.method == .direct { gaps += 1 }
            return odd.source?.method == .indexed && odd.isReady
        }
        #expect(gaps == 0, "the screen was empty")
        try await expectHeard(odd)
        #expect(odd.attempts == 0 && odd.failures.isEmpty && odd.rival == nil && odd.session?.owners == 1)
    }

    /// The file is slow to show its picture when it is looked at. It goes on loading, because the mark of MP3 can be a wrong one: real
    /// films with the older kind lost ten seconds when the player was given up for a film that then did not open.
    @Test func silentSound_startsBesideAVideoThatStillLoads() async throws {
        guard #available(iOS 27.0, *) else { return }
        let films = try await FilmScene("mp3-in-mp4.mp4") { Self.isPlayer($0) ? .silence : .content }
        let scene = try await scene(films, [.silentSound])
        defer { scene.end() }
        scene.queue.start()
        await eventually("loads") { scene.queue.current?.player != nil }
        let odd = try #require(scene.queue.current)
        var gaps = 0, hadRival = false
        await eventually("the film plays", within: 30) {
            if odd.player == nil { gaps += 1 }
            if odd.rival != nil { hadRival = true }
            return odd.source?.method == .indexed && odd.isReady
        }
        #expect(gaps == 0 && hadRival, "the player was given up \(gaps) times")
        try await expectHeard(odd)
        #expect(odd.attempts == 0 && odd.failures.isEmpty)
    }

    /// The file wins the race to the first picture while the film with its sound still loads. It must not end the film with that: nothing
    /// would start it again, and the video would stay silent.
    @Test func silentSound_comesAlsoWhenTheFileIsReadyFirst() async throws {
        guard #available(iOS 27.0, *) else { return }
        // Only what the app itself reads of the file is held back, and that is what the film is made of
        let isOpen = OSAllocatedUnfairLock(initialState: false), looks = OSAllocatedUnfairLock(initialState: 0)
        let films = try await FilmScene("mp3-in-mp4.mp4") { request in
            Self.isPlayer(request) || isOpen.withLock { $0 } ? .content : looks.withLock { $0 += 1; return $0 } > 3 ? .silence : .content
        }
        let scene = try await scene(films, [.silentSound])
        defer { scene.end() }
        scene.queue.start()
        await eventually("moving, as the file") { scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > 0.1 }
        let odd = try #require(scene.queue.current)
        await eventually("the film loads beside it") { odd.rival != nil }
        // The first source reports once more that it has all it needs, as at the end of its loading
        scene.queue.firstDataArrived(odd)
        scene.queue.loadSucceeded(odd)
        #expect(odd.rival != nil, "The film with the sound was given up")
        isOpen.withLock { $0 = true }
        await eventually("the film takes over", within: 30) { odd.source?.method == .indexed && odd.isReady }
        try await expectHeard(odd)
    }

    /// The mark of MP3 with the older Layer II inside, as in half of the real files. The index cannot carry it, and the packager can.
    @Test func olderSoundWithTheSameMark_comesFromThePackager() async throws {
        guard #available(iOS 27.0, *), PackagerLibrary.isIncluded else { return }
        let scene = try await scene(try await FilmScene("carried-mp2.mp4"), [.silentSound], methods: [.direct, .indexed, .packagedCopy])
        defer { scene.end() }
        scene.queue.start()
        await eventually("plays with the packager", within: 30) { scene.queue.current?.source?.method == .packagedCopy && scene.queue.current?.isReady == true }
        try await expectHeard(try #require(scene.queue.current))
    }

    /// The user goes to another place while the film with the sound loads. It takes over there, and not where it began.
    @Test func silentSound_comesWhereTheUserIsByThen() async throws {
        guard #available(iOS 27.0, *) else { return }
        let films = try await FilmScene("mp3-in-mp4.mp4")
        let scene = try await scene(films, [.silentSound])
        defer { scene.end() }
        scene.queue.start()
        await eventually("moving, as the file") { scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > 0.1 }
        let odd = try #require(scene.queue.current), length = try #require(odd.player?.currentItem?.duration.seconds)
        await eventually("the film loads beside it") { odd.rival != nil }
        let first = try #require(odd.rival), place = length * 0.8
        try #require(place > 4)
        odd.player?.pause()
        await odd.player?.seek(to: CMTime(seconds: place, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        #expect(odd.rival === first)
        await eventually("the film takes over", within: 30) { odd.source?.method == .indexed && odd.isReady }
        #expect(Self.time(of: odd) > place - 1.5, "It went back to \(Self.time(of: odd))")
    }

    /// The user leaves while the film with the sound still loads. Coming back must not bring the silent player again.
    @Test func silentSound_comesOnTheNextVisit() async throws {
        guard #available(iOS 27.0, *) else { return }
        let films = try await FilmScene("mp3-in-mp4.mp4")
        let scene = try await scene(films, [.silentSound])
        defer { scene.end() }
        scene.queue.start()
        await eventually("moving, as the file") { scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > 0.1 }
        let odd = try #require(scene.queue.current)
        await eventually("the film loads beside it") { odd.rival != nil }
        scene.queue.advance()
        scene.queue.park(odd)
        #expect(odd.source?.method == .indexed && odd.rival == nil && !odd.isPrimed)
        scene.queue.goBack()
        await eventually("moving") { scene.queue.current === odd && odd.isReady && odd.player?.rate == 1 }
        try await expectHeard(odd)
        #expect(odd.attempts == 0 && odd.failures.isEmpty)
    }

    /// The next one waits with its first picture. It is heard from its first moment.
    @Test func silentSound_comesToAVideoThatWaits() async throws {
        guard #available(iOS 27.0, *) else { return }
        let scene = try await scene(FilmScene("mp3-in-mp4.mp4"), [.silentSound], names: ["a", "odd"] + Self.good)
        defer { scene.end() }
        scene.queue.start()
        await eventually("the film is there", within: 30) { scene.odd?.source?.method == .indexed && scene.odd?.isReady == true }
        let odd = try #require(scene.odd)
        #expect(odd.player?.isMuted == true || odd.player?.rate == 0)
        scene.queue.advance()
        await eventually("moving") { scene.queue.current === odd && Self.time(of: odd) > 0.1 }
        try await expectHeard(odd)
        #expect(odd.attempts == 0 && odd.failures.isEmpty)
    }
}
}
