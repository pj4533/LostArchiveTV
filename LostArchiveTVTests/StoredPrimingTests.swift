//
//  StoredPrimingTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import ImageIO
import os
import Testing
@testable import LATV

extension QueueSuites {
/// What a queue does for a film from the byte store beyond loading it: first seconds without a player, going on after its item
/// has died, a second way beside a file that does not come, and a look into the file.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3)))
struct StoredPrimingTests {
    @MainActor private struct Scene {
        let films: FilmSessions
        let web: RangeServer
        let queue: PlaybackQueue
        let server: TestVideoServer
        var odd: QueueSlot? { queue.allSlots.first { $0.identifier == "odd" } }
        func end() {
            queue.endSession()
            server.stop()
        }
    }

    private static let good = (1...30).map { "good\($0)" }

    /// A list in which `odd` has these ways to be played, best first, and all others play a good file.
    ///
    /// - Parameters:
    ///   - sessions: when the films need a server of their own for the player.
    ///   - sources: from the address of the file.
    private func scene(_ films: FilmScene, names: [String], start: Double = 0, file: ArchiveFile? = nil, sessions: FilmSessions? = nil,
                       configure: (inout PlaybackQueue.Configuration) -> Void = { _ in },
                       sources: ((ArchiveFile, URL) -> [PlaybackSource])? = nil) async throws -> Scene {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good), library = Library(good: good), url = try films.web.url()
        let file = file ?? ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let permanent = try server.url("ok", "permanent.mp4")
        let ways = sources?(file, url) ?? [.stored(file: file, method: .indexed, mirrors: [url], download: url),
                                          .direct(file: file, url: permanent, download: url)]
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = sessions ?? films.films
        // Whatever it looks into stays in this test
        configuration.probe = FilmProbe(kinds: Self.kinds(), store: films.store)
        configuration.methods = [.direct, .indexed]
        configure(&configuration)
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            guard descriptor.identifier.identifier == "odd" else { return try await library.resolve(descriptor) }
            return ResolvedVideo(video: Self.video(file, url, ways, start: start), sources: ways)
        }
        return Scene(films: sessions ?? films.films, web: films.web, queue: queue, server: server)
    }

    private nonisolated static func video(_ file: ArchiveFile, _ url: URL, _ sources: [PlaybackSource], start: Double) -> CachedVideo {
        CachedVideo(identifier: "odd", collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: file,
                    videoURL: url, asset: sources[0].asset, startPosition: start, addedToFavoritesAt: nil, totalFiles: 1)
    }

    private static func time(of slot: QueueSlot?) -> Double { slot?.player?.currentTime().seconds ?? -1 }

    // MARK: - First seconds without a player

    /// Beyond the neighbours, a film gets its first seconds and its first picture from the store alone.
    @Test func indexedVideo_isPrimedWithoutAPlayer_andASwipeShowsItsExactFirstPicture() async throws {
        let films = try await FilmScene("ordinary.mp4")
        let scene = try await scene(films, names: Array(Self.good.prefix(6)) + ["odd"] + Self.good.dropFirst(6), start: 9.3)
        defer { scene.end() }
        scene.queue.start()

        var hadPlayer = false, wasPreparing = false
        await eventually("primed", within: 30) {
            if scene.odd?.player != nil { hadPlayer = true }
            if scene.odd?.isPreparing == true { wasPreparing = true }
            return scene.odd?.isPrimed == true
        }
        let odd = try #require(scene.odd), session = try #require(odd.session)
        #expect(!hadPlayer && wasPreparing && odd.player == nil && odd.state == .idle && !session.hasPlayer)
        #expect(odd.attempts == 0 && odd.failures.isEmpty && odd.source?.method == .indexed)
        #expect(session.owners == 1 && scene.films.count == 1 && scene.films.ports == 1, "The port is open before anybody swipes")
        // The keyframe before the place where the video starts
        let place = try #require(odd.primedTime)
        #expect(abs(place - 8) < 0.002 && session.stretch(from: place).isEnough && odd.holdsData)

        // The picture is the one of that very moment
        let picture = try #require(odd.picture.flatMap(Self.image))
        let file = AVURLAsset(url: try QueueTestClips.file("ordinary", type: "mp4"))
        let near = Self.distance(picture, try await Self.picture(of: file, at: place))
        let far = Self.distance(picture, try await Self.picture(of: file, at: place + 1))
        #expect(near < 6 && near * 2 < far, "\(near) from its own picture, \(far) from the one a second later")

        // And its player begins there
        for _ in 0..<12 where scene.queue.current !== odd {
            scene.queue.advance()
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(scene.queue.current === odd)
        var first: Double?
        await eventually("plays") {
            if odd.isReady, first == nil { first = odd.lastReading?.time }
            return odd.isReady && Self.time(of: odd) > place + 0.3
        }
        #expect(odd.startTime == place && abs((first ?? -1) - place) < 0.25, "ready at \(String(describing: first))")
        #expect(odd.attempts == 0 && odd.session === session && scene.films.count == 1)
    }

    /// What `prepareFilm` does when only a player has the decoder for the first picture, as for MPEG-4 Part 2 on a phone: the
    /// film gets its first seconds through a player, like a file. The simulator has a decoder for every clip, so the note that
    /// `prepareFilm` leaves is set by hand here.
    @Test func filmWhosePictureNeedsAPlayer_isPrimedThroughOne() async throws {
        let films = try await FilmScene("carried-mpeg4.mp4")
        let scene = try await scene(films, names: Self.good)
        defer { scene.end() }
        scene.queue.start()
        // Beside the feed, and so not next to the screen
        let slot = QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: "odd", collection: "test")))
        let url = try films.web.url(), file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let stored = PlaybackSource.stored(file: file, method: .indexed, mirrors: [url], download: url)
        slot.video = Self.video(file, url, [stored], start: 0)
        #expect(scene.queue.setSource(slot, stored) && scene.queue.primesWithoutPlayer(slot))
        slot.primesWithPlayer = true
        #expect(!scene.queue.primesWithoutPlayer(slot))

        scene.queue.startLoading(slot)
        #expect(slot.state == .buffering && slot.opening != nil && !slot.isPreparing)
        await eventually("has a player") { slot.player != nil }
        await eventually("primed, and the player is gone") { slot.isPrimed && slot.player == nil }
        #expect(slot.state == .idle && slot.attempts == 0 && slot.hadPicture && slot.session?.owners == 1)
        // What it knew of the film goes with the film
        slot.releaseData()
        #expect(!slot.primesWithPlayer && !slot.isPrimed && slot.session == nil && scene.films.count == 0)
    }

    // MARK: - Going on

    /// The servers send the first seconds and then nothing. The film waits. Its item is cut off from the server in this app, as
    /// after five minutes without a byte, and dies. Nothing of that is a failure: when the bytes come, the film goes on where it was.
    @Test func silentSourceForAMinute_goesOn_andCountsNoAttempt() async throws {
        // The index and about ten seconds of film
        let limit = 30_000, isOpen = OSAllocatedUnfairLock(initialState: false)
        let films = try await FilmScene("ordinary.mp4") { request in
            if isOpen.withLock({ $0 }) { return .content }
            return request.range.lowerBound < limit ? .stop(limit - request.range.lowerBound) : .silence
        }
        let server = MediaServer()
        let scene = try await scene(films, names: ["odd"] + Self.good, sessions: FilmSessions(store: films.store, server: server, conditions: { AsyncStream { _ in } }))
        defer { scene.end() }
        scene.queue.start()
        await eventually("plays, and runs out of film", within: 30) {
            scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > 1 && scene.queue.current.map(scene.queue.isStarved) == true
        }
        let odd = try #require(scene.queue.current), session = try #require(odd.session)
        #expect(odd.identifier == "odd" && odd.isStored)

        // What ends the request of the player
        await server.suspend()
        var wrong: [String] = [], place = 0.0
        await eventually("its item has died", within: 80) {
            if odd.state == .waiting || odd.attempts > 0 || !odd.isStored { wrong.append("\(odd.state) \(odd.attempts) \(odd.methodName)") }
            if odd.player != nil { place = max(place, Self.time(of: odd)) }
            return odd.player == nil && odd.opening != nil || !wrong.isEmpty
        }
        #expect(wrong.isEmpty, "\(wrong)")
        #expect(odd.state == .buffering && odd.session === session && place > 1)
        // The picture it stood still at stays
        let standing = try #require(odd.picture.flatMap(Self.image), "nothing to show while it waits")
        let clip = AVURLAsset(url: try QueueTestClips.file("ordinary", type: "mp4"))
        let near = Self.distance(standing, try await Self.picture(of: clip, at: place)), far = Self.distance(standing, try await Self.picture(of: clip, at: place - 1.5))
        #expect(near < 6 && near * 2 < far, "\(near) from the picture at \(place), \(far) from an earlier one")
        await always("waits for the bytes", for: 3) { odd.state == .buffering && odd.player == nil && odd.attempts == 0 }

        _ = await server.resume()
        isOpen.withLock { $0 = true }
        await eventually("goes on", within: 30) { odd.isReady && Self.time(of: odd) > place + 1 }
        #expect(odd.startTime > place - 1.01 && odd.startTime <= place + 0.5, "from \(odd.startTime) after \(place)")
        #expect(odd.attempts == 0 && odd.waits == 0 && odd.failures.isEmpty && odd.tried.isEmpty && odd.source?.method == .indexed)
        #expect(odd.session === session && session.owners == 1 && scene.films.count == 1)
    }

    /// The first seconds are there, and no server gives out the rest. Nothing will ever come for the next piece, so the film must not count
    /// as one that waits for bytes: its player asks again and again for up to two minutes, with a picture that stands still.
    @Test func pieceThatCannotBeMade_goesOnInTheNextWay() async throws {
        let limit = 30_000
        let films = try await FilmScene("ordinary.mp4") { request in
            request.range.lowerBound < limit ? .stop(limit - request.range.lowerBound) : .status(404)
        }
        let scene = try await scene(films, names: ["odd"] + Self.good)
        defer { scene.end() }
        scene.queue.start()
        await eventually("plays") { scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > 1 }
        let odd = try #require(scene.queue.current)
        #expect(odd.isStored && odd.attempts == 0)
        var place = 0.0, moved = ProcessInfo.processInfo.systemUptime, longest = 0.0
        await eventually("goes on from the file", within: 60) {
            let time = Self.time(of: odd), now = ProcessInfo.processInfo.systemUptime
            if odd.isStored { place = max(place, time) }
            if odd.player?.timeControlStatus == .playing { moved = now } else { longest = max(longest, now - moved) }
            return !odd.isStored && odd.isReady && time > place + 0.5
        }
        #expect(odd.startTime > place - 1.01 && odd.startTime < place + 0.5, "from \(odd.startTime) after \(place)")
        #expect(longest < 12, "It stood still for \(longest) s")
        #expect(scene.queue.current === odd && scene.films.count == 0)
    }

    /// An item that could not reach the server in this app gets a successor. One that failed with everything in hand does not.
    @Test func renewal_isOnlyForWhatBytesOrTheServerExplain() async throws {
        let scene = try await scene(FilmScene("ordinary.mp4"), names: ["odd"] + Self.good, start: 9.3)
        defer { scene.end() }
        scene.queue.start()
        await eventually("plays") {
            scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > 9 && scene.queue.current.map(scene.queue.isStarved) == false
        }
        let odd = try #require(scene.queue.current), session = try #require(odd.session)
        #expect(!scene.queue.renew(odd, after: nil) && !scene.queue.renew(odd, after: NSError(domain: "CoreMediaErrorDomain", code: -19602)))
        #expect(odd.isReady && odd.player != nil)

        let place = Self.time(of: odd)
        let unreachable = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: URLError(.cannotConnectToHost)])
        #expect(scene.queue.renew(odd, after: unreachable))
        #expect(odd.state == .buffering && odd.player == nil && odd.opening != nil)
        await eventually("plays again") { odd.isReady && Self.time(of: odd) > place + 0.5 }
        #expect(odd.startTime > place - 1.01 && odd.startTime < place + 0.5 && Self.time(of: odd) < place + 6)
        #expect(odd.attempts == 0 && odd.failures.isEmpty && odd.session === session && session.owners == 1)
    }

    // MARK: - Another way beside the first

    /// All pictures come first in the file, then all sound, from a server that gives each connection the same little. The file
    /// itself sends megabytes that its player can do nothing with. Made from the index, the film needs two small parts of it.
    @Test func nextMethod_startsBesideTheFirst() async throws {
        let film = try await RepeatedFilm.long(isApart: true), place = 2000.0
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: "\(film.data.count)", length: "\(film.seconds)")
        let scene = try await scene(FilmScene(content: film.data, pace: 400_000), names: ["odd"] + Self.good, start: place, file: file) { file, url in
            [.direct(file: file, url: url, download: url), .stored(file: file, method: .indexed, mirrors: [url], download: url)]
        }
        defer { scene.end() }
        scene.queue.start()
        var hadRival = false, wrong: [String] = []
        await eventually("plays", within: 90) {
            guard let odd = scene.queue.current else { return false }
            if odd.rival != nil { hadRival = true }
            if odd.state == .waiting || odd.attempts > 0 { wrong.append("\(odd.state) \(odd.attempts) \(odd.methodName)") }
            return odd.isReady && Self.time(of: odd) > place + 0.3 || !wrong.isEmpty
        }
        let odd = try #require(scene.queue.current)
        #expect(wrong.isEmpty, "\(wrong)")
        #expect(hadRival && odd.rival == nil && odd.source?.method == .indexed, "played as \(odd.methodName)")
        #expect(odd.attempts == 0 && odd.failures.isEmpty && odd.tried.isEmpty)
        let session = try #require(odd.session)
        #expect(session.owners == 1 && scene.films.count == 1 && scene.films.ports == 1)
        #expect(odd.player?.allowsExternalPlayback == false && odd.player?.currentItem?.preferredForwardBufferDuration == SlotReadiness.neededSeconds)

        scene.queue.endSession()
        #expect(session.isEnded && scene.films.count == 0)
    }

    /// The file comes in time, so the film that started beside it is let go, and nobody keeps it.
    @Test func methodRival_thatLoses_letsItsFilmGo() async throws {
        let scene = try await scene(FilmScene("ordinary.mp4"), names: ["odd"] + Self.good) { file, url in
            [.direct(file: file, url: url, download: url), .stored(file: file, method: .indexed, mirrors: [url], download: url)]
        }
        defer { scene.end() }
        let slot = QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: "odd", collection: "test")))
        let url = try scene.web.url(), file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let stored = PlaybackSource.stored(file: file, method: .indexed, mirrors: [url], download: url)
        let session = try #require(scene.films.session(for: stored.film, identifier: "odd"))
        var outcome: [PlaybackFailure?] = []
        let rival = RivalLoad(source: stored, start: 0, session: session) { _, failure in outcome.append(failure) }
        slot.rival = rival
        #expect(session.owners == 1)
        await eventually("ready") { rival.isReady }
        #expect(outcome == [nil] && rival.player != nil && session.hasPlayer)
        scene.queue.endRace(slot)
        #expect(slot.rival == nil && session.owners == 0 && session.isEnded && scene.films.count == 0)
    }

    /// The file fails while the film beside it has no player yet. The slot waits for that film, and no attempt is counted twice.
    @Test func firstSource_thatFailsBeforeTheRivalHasAPlayer_leavesTheFilmToTheSlot() async throws {
        // 40 seconds in 83 kB, from a server that sends 4 kB each second
        let films = try await FilmScene("ordinary.mp4", pace: 4000), silent = try await RangeServer(Data(count: 10)) { _ in .silence }
        let scene = try await scene(films, names: ["odd"] + Self.good, sources: { file, url in
            [.direct(file: file, url: (try? silent.url()) ?? url, download: url), .stored(file: file, method: .indexed, mirrors: [url], download: url)]
        })
        defer { scene.end() }
        scene.queue.start()
        await eventually("loads") { scene.queue.current?.player != nil }
        let odd = try #require(scene.queue.current), source = try #require(odd.sources.last)
        let session = try #require(scene.films.session(for: source.film, identifier: "odd"))
        odd.hadRival = true
        odd.rival = RivalLoad(source: source, start: 0, session: session, onChange: scene.queue.rivalHandler(for: odd, source))
        #expect(odd.rival?.player == nil && session.owners == 1)

        scene.queue.playbackFailed(odd, .timedOut)

        #expect(odd.source?.method == .indexed && odd.session === session && session.owners == 1 && odd.rival == nil)
        await eventually("plays", within: 30) { odd.isReady && Self.time(of: odd) > 0.3 }
        #expect(odd.attempts == 1 && odd.source?.method == .indexed)
    }

    /// A film in the stock needs no player, and one that takes long makes room for the next. With servers that say nothing, more and more
    /// of them shared the few connections, and the film that the user came to was behind all others.
    @Test func filmsThatTakeLong_areNotPreparedWithoutEnd() async throws {
        let web = try await RangeServer(Data(count: 10)) { _ in .silence }, films = try await FilmScene("ordinary.mp4")
        let good = try await QueueTestClips.shared.clip(seconds: 30), url = try web.url()
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.probe = FilmProbe(kinds: Self.kinds(), store: films.store)
        configuration.methods = [.direct, .indexed]
        configuration.makesRoomAfter = 0.1
        configuration.slowAfter = 0.3
        let library = Library(good: good)
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(["good"] + (1...60).map { "film\($0)" }) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            let name = descriptor.identifier.identifier
            guard name != "good" else { return try await library.resolve(descriptor) }
            let file = ArchiveFile(name: "\(name).mp4", format: "h.264", size: nil, length: nil)
            let source = PlaybackSource.stored(file: file, method: .indexed, mirrors: [url], download: url)
            return ResolvedVideo(video: Self.video(file, url, [source], start: 0), sources: [source])
        }
        defer { queue.endSession() }
        queue.start()
        var most = 0
        await always("a few at a time", for: 4) {
            most = max(most, queue.allSlots.filter(\.isPreparing).count)
            return most <= configuration.mostPreparing
        }
        #expect(most >= configuration.parallelLoads, "\(most) at a time")
    }

    /// The places above are for films that arrive. The first ones here come from a server that says nothing, and stay. The ones after
    /// them are prepared all the same, and there is an end to the silent ones too.
    @Test func silentFilms_leaveThePlacesToOthers() async throws {
        let web = try await RangeServer(Data(count: 10)) { _ in .silence }, films = try await FilmScene("ordinary.mp4")
        let good = try await QueueTestClips.shared.clip(seconds: 30), silent = try web.url(), answering = try films.web.url()
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.probe = FilmProbe(kinds: Self.kinds(), store: films.store)
        configuration.methods = [.direct, .indexed]
        configuration.makesRoomAfter = 0.1
        configuration.slowAfter = 0.3
        configuration.silentAfter = 1
        configuration.mostPreparing = 4
        configuration.mostSilent = 6
        let library = Library(good: good)
        // Those next to the first one have a player, and are not prepared. Of the silent ones more come than there are places.
        let names = (1...4).map { "good\($0)" } + (1...5).map { "silent\($0)" } + (1...4).map { "film\($0)" } + (6...40).map { "silent\($0)" }
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            let name = descriptor.identifier.identifier
            guard !name.hasPrefix("good") else { return try await library.resolve(descriptor) }
            let url = name.hasPrefix("silent") ? silent : answering
            let file = ArchiveFile(name: "\(name).mp4", format: "h.264", size: nil, length: nil)
            let source = PlaybackSource.stored(file: file, method: .indexed, mirrors: [url], download: url)
            return ResolvedVideo(video: Self.video(file, url, [source], start: 0), sources: [source])
        }
        defer { queue.endSession() }
        queue.start()
        var most = 0
        await eventually("the others are prepared", within: 15) {
            most = max(most, queue.allSlots.filter(\.isPreparing).count)
            return queue.allSlots.filter { $0.identifier.hasPrefix("film") && $0.isPrimed }.count == 4
        }
        await always("not without end", for: 3) {
            most = max(most, queue.allSlots.filter(\.isPreparing).count)
            return most <= 10
        }
        #expect(queue.allSlots.filter { $0.identifier.hasPrefix("silent") }.allSatisfy { $0.attempts == 0 && !$0.isUnavailable })
    }

    /// In Home, films that wait for a silent server make room like any other video with trouble. They never fail, so nothing else ends that.
    @Test func manySilentFilms_goBackToTheFeed() async throws {
        let web = try await RangeServer(Data(count: 10)) { _ in .silence }, films = try await FilmScene("ordinary.mp4"), url = try web.url()
        let good = try await QueueTestClips.shared.clip(seconds: 30), stuck = (0..<9).map { "stuck\($0)" }
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.probe = FilmProbe(kinds: Self.kinds(), store: films.store)
        configuration.methods = [.direct, .indexed]
        configuration.putsBackAfter = 0.5
        configuration.slowAfter = 0.3
        let library = Library(good: good), counter = Counter(["v0"] + stuck)
        let source = RandomFeedSource(retryDelay: 0.05, returnDelays: (60, 60)) { count, _, _ in await counter.take(count) }
        let queue = PlaybackQueue(source: source, configuration: configuration, connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            let name = descriptor.identifier.identifier
            guard name.hasPrefix("stuck") else { return try await library.resolve(descriptor) }
            let file = ArchiveFile(name: "\(name).mp4", format: "h.264", size: nil, length: nil)
            let source = PlaybackSource.stored(file: file, method: .indexed, mirrors: [url], download: url)
            return ResolvedVideo(video: Self.video(file, url, [source], start: 0), sources: [source])
        }
        defer { queue.endSession() }
        queue.start()
        func waiting() -> Int { queue.ahead.filter { $0.identifier.hasPrefix("stuck") }.count }
        await eventually("all wait") { waiting() > 6 && queue.allSlots.filter { $0.identifier.hasPrefix("stuck") && $0.state == .buffering }.count > 6 }
        for _ in 0..<100 where waiting() > 6 {
            if queue.next?.isReady == true { queue.advance() }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(waiting() <= 6 && waiting() > 0 && queue.unplayable.isEmpty)
        #expect(films.films.count <= waiting(), "The films of the others are let go")
    }

    // MARK: - AirPlay

    /// A television cannot reach the server in this app. So the films that were looked up before it was connected change to the file, the
    /// one on screen where it is, and those in the stock although they are loaded.
    @Test func filmsFollowTheRoute() async throws {
        let films = try await FilmScene("ordinary.mp4"), url = try films.web.url()
        let outputs = OSAllocatedUnfairLock<[AVAudioSession.Port]>(initialState: [.builtInSpeaker]), center = NotificationCenter()
        let route = ExternalRoute(outputs: { outputs.withLock { $0 } }, center: center)
        func connect(_ port: AVAudioSession.Port) {
            outputs.withLock { $0 = [port] }
            center.post(name: AVAudioSession.routeChangeNotification, object: nil)
        }
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.probe = FilmProbe(kinds: Self.kinds(), store: films.store)
        configuration.methods = [.direct, .indexed]
        configuration.route = route
        let names = (1...40).map { "film\($0)" }
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            let file = ArchiveFile(name: "\(descriptor.identifier.identifier).mp4", format: "h.264", size: nil, length: nil)
            let stored = PlaybackSource.stored(file: file, method: .indexed, mirrors: [url], download: url)
            let direct = PlaybackSource.direct(file: file, url: url, download: url)
            // As `MethodRouter` does for a film whose sound is far from its picture. The third has no direct way.
            let sources = descriptor.identifier.identifier == "film3" ? [stored] : route.hasExternalRoute ? [direct, stored] : [stored, direct]
            return ResolvedVideo(video: Self.video(file, url, sources, start: 0), sources: sources)
        }
        defer { queue.endSession() }
        queue.start()
        func stock() -> [QueueSlot] { queue.ahead.filter { !queue.liveIDs.contains($0.id) && $0.isPrimed } }
        await eventually("plays, with a stock", within: 40) { Self.time(of: queue.current) > 1.5 && stock().count >= 4 }
        #expect(queue.allSlots.allSatisfy { $0.source?.isStored ?? true })
        let current = try #require(queue.current), prepared = stock(), place = Self.time(of: current)

        connect(.airPlay)
        await eventually("goes on from the file") { current.source?.method == .direct && current.isReady && Self.time(of: current) > place + 0.5 }
        #expect(queue.current === current && current.player?.allowsExternalPlayback == true && current.attempts == 0)
        #expect(current.startTime > place - 1.01 && current.startTime < place + 1.5, "from \(current.startTime) after \(place)")
        await eventually("the others follow") { queue.allSlots.allSatisfy { $0.source?.isStored != true || $0.identifier == "film3" } }
        #expect(queue.allSlots.first { $0.identifier == "film3" }?.source?.isStored == true, "It has no other way")
        await eventually("and are prepared again", within: 40) { prepared.prefix(3).allSatisfy(\.isSwipeReady) }

        // Back on the phone, what is loaded stays as it is, and the rest is played as before
        connect(.builtInSpeaker)
        await eventually("the last ones change back") { queue.allSlots.last { $0.source != nil }?.source?.isStored == true }
        #expect(current.source?.method == .direct && current.isReady && prepared[0].source?.method == .direct)
    }

    // MARK: - A look into the file

    /// What a lookup gives for `odd`, with what is known about the file by then: the real table, from the real cache.
    private func routedScene(_ films: FilmScene, names: [String], kinds: KindCache, settings: MethodRouter.Settings,
                             configure: (inout PlaybackQueue.Configuration) -> Void = { _ in }) async throws -> (Scene, FilmProbe) {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good), library = Library(good: good), url = try films.web.url()
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.methods = settings.methods
        let probe = FilmProbe(kinds: kinds, store: films.store)
        configuration.probe = probe
        configure(&configuration)
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            guard descriptor.identifier.identifier == "odd" else { return try await library.resolve(descriptor) }
            let stored = FilmSource(file: file, method: .indexed, mirrors: [url]).stored(identifier: "odd")
            let known = await kinds.kind(of: stored).map { [file.name: $0] } ?? [:]
            let sources = try VideoResolver.routed([file], direct: [.direct(file: file, url: url, download: url)], settings: settings,
                                                   kinds: known) { _ in ([url], url) }
            return ResolvedVideo(video: Self.video(file, url, sources, start: 0), sources: sources)
        }
        return (Scene(films: films.films, web: films.web, queue: queue, server: server), probe)
    }

    private static func kinds() -> KindCache {
        KindCache(url: FileManager.default.temporaryDirectory.appending(path: "kinds-\(UUID().uuidString).json"), delay: 60)
    }

    private nonisolated static func isPlayer(_ request: RangeServer.Request) -> Bool {
        request.headers["user-agent"]?.contains("AppleCoreMedia") ?? false
    }

    /// HEVC under the name `hev1`, which AVPlayer never shows. The metadata calls it h.264 like any other. A look at its first
    /// bytes tells, and the video changes its way before the first one has failed.
    @Test func probe_movesARelabelledFilmToIndexed_beforeItsPicture() async throws {
        let kinds = Self.kinds(), settings = MethodRouter.Settings(methods: [.direct, .indexed], indexed: [.relabelled])
        // The file itself does not come, so that nothing here depends on which of the two is faster
        let films = try await FilmScene("hevc-hev1.mp4") { Self.isPlayer($0) ? .silence : .content }
        let (scene, probe) = try await routedScene(films, names: ["a", "odd"] + Self.good, kinds: kinds, settings: settings) { $0.stallDeadline = 20 }
        defer { scene.end() }
        scene.queue.start()
        var ways: [String] = []
        await eventually("plays as a film", within: 30) {
            if let odd = scene.odd, odd.video != nil, ways.last != odd.methodName { ways.append(odd.methodName) }
            return scene.odd?.isReady == true
        }
        let odd = try #require(scene.odd)
        #expect(ways == ["direct", "indexed"], "\(ways)")
        #expect(odd.source?.method == .indexed && odd.attempts == 0 && odd.failures.isEmpty && odd.tried.isEmpty && odd.waits == 0)
        // Every video that was to be played directly is looked at, one after the other
        #expect(probe.count >= 1)
        #expect(odd.sources.first?.method == .indexed, "\(odd.sources.map(\.method))")
        let stored = FilmSource(file: try #require(odd.source?.file), method: .indexed, mirrors: []).stored(identifier: "odd")
        #expect(await kinds.kind(of: stored)?.picture != nil)
        #expect(odd.session?.owners == 1 && scene.films.count == 1)
    }

    /// The same film, and this time its file comes. The player opens it and has read the mark by then, so the video leaves the
    /// file at once: it does not wait until a black screen counts as a failure, and not for a look either. Here no look can
    /// tell, because looks take turns and the one before never ends.
    @Test func playerThatOpensARelabelledFile_leavesItWithoutAFailure() async throws {
        let kinds = Self.kinds(), settings = MethodRouter.Settings(methods: [.direct, .indexed], indexed: [.relabelled])
        let films = try await FilmScene("hevc-hev1.mp4")
        let (scene, probe) = try await routedScene(films, names: ["a", "odd"] + Self.good, kinds: kinds, settings: settings)
        defer { scene.end() }
        let silent = try await RangeServer(Data(count: 100_000)) { _ in .silence }
        let other = ArchiveFile(name: "other.mp4", format: "h.264", size: "100000", length: nil)
        probe.probe.patience = 120
        probe.look(at: other, stored: FilmSource(file: other, method: .indexed, mirrors: [try silent.url()]).stored(identifier: "other"),
                   priority: .stock) {}
        scene.queue.start()
        var ways: [String] = []
        await eventually("plays as a film", within: 30) {
            if let odd = scene.odd, odd.video != nil, ways.last != odd.methodName { ways.append(odd.methodName) }
            return scene.odd?.isReady == true
        }
        let odd = try #require(scene.odd)
        #expect(ways == ["direct", "indexed"], "\(ways)")
        #expect(odd.attempts == 0 && odd.failures.isEmpty && odd.tried.isEmpty && odd.unfit.isEmpty && odd.waits == 0,
                "\(odd.attempts) attempts, \(odd.failures)")
        #expect(probe.count == 1 && probe.isBusy, "A look told it, and not the player")
        #expect(odd.source.map { odd.unreadable.contains($0.file.name) } == true, "The trim screen would load the file, and show nothing")
        #expect(scene.web.requests.contains(where: Self.isPlayer), "The file was never opened")
        #expect(odd.session?.owners == 1 && scene.films.count == 1)
    }

    /// What the switch for such films decides once the file is known. With it the video plays from its index, and its file is
    /// never opened. Without it the index is no way for such a film, and the video is not offered: it never shows a black picture.
    @Test(arguments: [false, true]) func relabelledFilm_playsInAQueue_whenItsKindIsSwitchedOn(isOn: Bool) async throws {
        let kinds = Self.kinds(), settings = MethodRouter.Settings(methods: [.direct, .indexed], indexed: isOn ? [.relabelled] : [])
        let films = try await FilmScene("hevc-hev1.mp4")
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let known = try await MediaProbeTests.examine(try MediaProbeTests.clip("hevc-hev1.mp4"))
        #expect(known.picture?.isRelabelled == true)
        await kinds.note(known, of: FilmSource(file: file, method: .indexed, mirrors: [try films.web.url()]).stored(identifier: "odd"))
        let (scene, probe) = try await routedScene(films, names: ["odd"] + Self.good, kinds: kinds, settings: settings)
        defer { scene.end() }
        scene.queue.start()
        if isOn {
            await eventually("plays", within: 30) { scene.odd?.isReady == true && Self.time(of: scene.odd) > 0.5 }
            let odd = try #require(scene.odd)
            #expect(scene.queue.current === odd && odd.source?.method == .indexed && odd.attempts == 0 && odd.failures.isEmpty)
            #expect(odd.sources.allSatisfy { $0.method != .direct }, "\(odd.sources.map(\.method))")
            #expect(odd.player?.currentItem?.presentationSize == CGSize(width: 128, height: 96))
        } else {
            await eventually("is not offered", within: 20) { scene.odd?.isUnavailable == true }
            #expect(scene.odd?.player == nil && scene.odd?.hadPicture != true && scene.films.count == 0)
        }
        #expect(!scene.web.requests.contains(where: Self.isPlayer), "The file was opened, which shows nothing")
        // Known already. The looks that run are at the other videos
        #expect(scene.odd?.probe == QueueSlot.Probe.none)
        withExtendedLifetime(probe) {}
    }

    /// What the player's own tracks say about the mark of the picture.
    @Test(arguments: [("hevc-hev1.mp4", true), ("h264-avc3.mp4", true), ("hevc-hev1-opus.mp4", true), ("carried-hevc.mp4", false),
                      ("ordinary.mp4", false), ("carried-mp3.mp4", false)])
    func marksThatThePlayerNeverShows_areReadFromItsTracks(clip: String, isRelabelled: Bool) async throws {
        let parts = clip.split(separator: ".").map(String.init)
        let asset = AVURLAsset(url: try QueueTestClips.file(parts[0], type: parts[1]))
        #expect(await PlaybackQueue.hasRelabelledPicture(asset) == isRelabelled)
    }

    /// The look hangs, and nothing waits for it: not the first video of the launch, which it does not even begin beside, and not
    /// a swipe.
    @Test func probe_neverDelaysDirect() async throws {
        let kinds = Self.kinds(), settings = MethodRouter.Settings(methods: [.direct, .indexed], indexed: [.relabelled])
        let films = try await FilmScene("ordinary.mp4") { Self.isPlayer($0) ? .content : .silence }
        let (scene, probe) = try await routedScene(films, names: ["odd"] + Self.good, kinds: kinds, settings: settings)
        defer { scene.end() }
        probe.probe.patience = 6
        scene.queue.start()
        var early = 0
        await eventually("the first video plays") {
            if scene.queue.current?.isReady != true { early = max(early, probe.count) }
            return scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > 0.3
        }
        let odd = try #require(scene.queue.current)
        #expect(odd.identifier == "odd" && odd.source?.method == .direct && odd.probe != .none)
        #expect(early == 0, "A look began while the first video of the launch was loading")

        // Videos that have shown nothing yet are looked at first, and they answer. Then this one, which does not.
        await eventually("the look at the first video begins", within: 40) { scene.web.requests.contains { !Self.isPlayer($0) } }
        let looks = probe.count
        #expect(probe.isBusy && looks >= 1)
        // It hangs, and the queue goes on
        await eventually("the next one is ready") { scene.queue.readyAhead(1) }
        scene.queue.advance()
        await eventually("the next one plays") { scene.queue.current?.isReady == true && Self.time(of: scene.queue.current) > 0.3 }
        #expect(probe.isBusy && probe.count == looks, "The look ended too soon to show anything")
        #expect(scene.queue.current !== odd)
        await eventually("the look gives up", within: 15) { !probe.isBusy || probe.count > looks }
        #expect(odd.source?.method == .direct && odd.attempts == 0 && odd.sources.first?.method == .direct)
        #expect(await kinds.kind(of: FilmSource(file: try #require(odd.source?.file), method: .indexed, mirrors: []).stored(identifier: "odd")) == nil)
    }

    /// With only the direct way switched on, nobody looks into anything.
    @Test func probe_isOffWhileOnlyDirectIsSwitchedOn() async throws {
        let kinds = Self.kinds(), films = try await FilmScene("ordinary.mp4")
        let (scene, probe) = try await routedScene(films, names: ["odd"] + Self.good, kinds: kinds, settings: MethodRouter.Settings())
        defer { scene.end() }
        scene.queue.start()
        await eventually("ready") { scene.queue.current?.isReady == true && scene.queue.readyAhead(2) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(probe.count == 0 && scene.queue.allSlots.allSatisfy { $0.probe == .none })
    }

    // MARK: - Pictures

    private static func image(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    private static func picture(of asset: AVAsset, at seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 60_000)).image
    }

    /// How different two pictures are on average, of 255.
    private static func distance(_ one: CGImage, _ other: CGImage) -> Double {
        func pixels(_ image: CGImage) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: 128 * 96)
            pixels.withUnsafeMutableBytes { raw in
                CGContext(data: raw.baseAddress, width: 128, height: 96, bitsPerComponent: 8, bytesPerRow: 128, space: CGColorSpaceCreateDeviceGray(),
                          bitmapInfo: CGImageAlphaInfo.none.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 96))
            }
            return pixels
        }
        return zip(pixels(one), pixels(other)).reduce(0.0) { $0 + Double(abs(Int($1.0) - Int($1.1))) } / Double(128 * 96)
    }
}
}
