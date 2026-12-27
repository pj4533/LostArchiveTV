//
//  PackagedQueueTests.swift
//  LostArchiveTVTests
//

#if canImport(Packager)
import AVFoundation
import Foundation
import ImageIO
import os
import Testing
import UIKit
@testable import LATV

extension QueueSuites {
/// Films that the packager library reads, in a queue: a container that iOS does not read under a name that the app offers, the
/// first picture without a player, and the life of the app.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3)))
struct PackagedQueueTests {
    @MainActor struct Scene {
        let films: FilmSessions
        let store: RangeStore
        let queue: PlaybackQueue
        let server: TestVideoServer
        let center: NotificationCenter
        /// Keeps the servers of the clips.
        let webs: [RangeServer]

        func slot(_ name: String = "odd") -> QueueSlot? { queue.allSlots.first { $0.identifier == name } }
        var time: Double { queue.current?.player?.currentTime().seconds ?? -1 }

        /// Everything that hears about it in the app.
        func leave() {
            queue.setInBackground(true)
            LostArchiveTVApp.tell(films, about: .background)
            center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        }

        func comeBack() {
            center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            queue.setInBackground(false)
            LostArchiveTVApp.tell(films, about: .active)
        }

        func end() {
            queue.endSession()
            server.stop()
        }
    }

    static let good = (1...30).map { "good\($0)" }

    /// A list in which every name that begins with `odd` is a clip, and all others play a good file.
    ///
    /// - Parameters:
    ///   - clip: with its type, like `ts-as-mp4.mp4`.
    ///   - clips: other clips than that one, by the name in the list.
    ///   - sources: the ways to play it, from its file and its address. Nil asks the real table, with what `kind` says is known.
    static func scene(_ clip: String, clips: [String: String] = [:], names: [String], methods: Set<PlaybackMethod>, start: Double = 0,
                      kind: MediaKind? = nil, ledger: MemoryLedger? = nil, configure: (inout PlaybackQueue.Configuration) -> Void = { _ in },
                      sources: ((ArchiveFile, URL) -> [PlaybackSource])? = nil,
                      file: ArchiveFile = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)) async throws -> Scene {
        let center = NotificationCenter(), store = RangeStore(throttle: ArchiveThrottle(), disk: nil, cookie: { nil })
        let films = FilmSessions(store: store, server: MediaServer(), conditions: { AsyncStream { _ in } }, turns: ConverterTurn(center: center))
        var webs: [String: RangeServer] = [:]
        for name in Set(clips.values).union([clip]) {
            let parts = name.split(separator: ".").map(String.init)
            webs[name] = try await RangeServer(try Data(contentsOf: QueueTestClips.file(parts[0], type: parts[1])))
        }
        let addresses = try webs.mapValues { try $0.url() }
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good), library = Library(good: good)
        // `file` is what the app offers today: the name of an MP4 file, whatever is inside
        let settings = MethodRouter.Settings(methods: methods)
        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films
        if let ledger { configuration.ledger = ledger }
        configuration.probe = FilmProbe(kinds: KindCache(url: FileManager.default.temporaryDirectory.appending(path: "kinds-\(UUID().uuidString).json"), delay: 60),
                                        store: store)
        configuration.methods = methods
        configure(&configuration)
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(names) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            let name = descriptor.identifier.identifier
            guard name.hasPrefix("odd"), let url = addresses[clips[name] ?? clip] else { return try await library.resolve(descriptor) }
            let direct = PlaybackSource.direct(file: file, url: url, download: url)
            let ways = try sources?(file, url) ?? VideoResolver.routed([file], direct: [direct], settings: settings,
                                                                       kinds: kind.map { [file.name: $0] } ?? [:]) { _ in ([url], url) }
            let video = CachedVideo(identifier: name, collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil), mp4File: file,
                                    videoURL: url, asset: ways[0].asset, startPosition: start, addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: ways)
        }
        return Scene(films: films, store: store, queue: queue, server: server, center: center, webs: Array(webs.values))
    }

    static func stored(_ methods: PlaybackMethod...) -> (ArchiveFile, URL) -> [PlaybackSource] {
        { file, url in methods.map { .stored(file: file, method: $0, mirrors: [url], download: url, needsPieces: true) } }
    }

    static func film(of slot: QueueSlot?) -> PackagedFilm? { slot?.session?.film as? PackagedFilm }

    // MARK: - The switch

    /// A transport stream that somebody named `.mp4`. The metadata calls it h.264 like any other, and AVPlayer cannot read it.
    /// With the packaged copy switched on it plays, picture and sound, and nothing is counted against the video on the way.
    @Test(arguments: [false, true]) func transportStreamNamedMP4_playsOnlyWithItsSwitch(isOn: Bool) async throws {
        let scene = try await Self.scene("ts-as-mp4.mp4", names: ["odd"] + Self.good, methods: isOn ? [.direct, .packagedCopy] : [.direct])
        defer { scene.end() }
        scene.queue.start()
        guard isOn else {
            await eventually("the file is given up", within: 60) { scene.slot()?.isUnavailable == true }
            #expect(scene.films.count == 0)
            return
        }
        await eventually("plays", within: 60) { scene.slot()?.isReady == true && scene.time > 0.5 }
        let odd = try #require(scene.slot()), film = try #require(Self.film(of: odd)), description = try #require(await film.description)
        #expect(scene.queue.current === odd && odd.source?.method == .packagedCopy && !odd.isUnavailable)
        #expect(description.container.contains("mpegts") && !description.convertsPicture && description.sound == "aac")
        let tracks = odd.player?.currentItem?.tracks ?? []
        #expect(tracks.contains { $0.assetTrack?.mediaType == .audio && $0.isEnabled } && odd.player?.isMuted == false, "It has its sound")
        #expect(odd.player?.allowsExternalPlayback == false && scene.films.ports == 1)
    }

    // MARK: - First seconds without a player

    /// Beyond the neighbours, a packaged film gets its first pieces and its first picture without a player. A swipe finds the picture
    /// that its player then starts with.
    @Test func packagedFilm_isPrimedWithoutAPlayer_andItsPlayerBeginsWithThatPicture() async throws {
        let scene = try await Self.scene("mkv-h264.mkv", names: Array(Self.good.prefix(6)) + ["odd"] + Self.good.dropFirst(6),
                                         methods: [.direct, .packagedCopy], start: 2.6, sources: Self.stored(.packagedCopy))
        defer { scene.end() }
        scene.queue.start()
        var hadPlayer = false, wasPreparing = false
        await eventually("primed", within: 30) {
            if scene.slot()?.player != nil { hadPlayer = true }
            if scene.slot()?.isPreparing == true { wasPreparing = true }
            return scene.slot()?.isPrimed == true
        }
        let odd = try #require(scene.slot()), session = try #require(odd.session), place = try #require(odd.primedTime)
        #expect(!hadPlayer && wasPreparing && odd.player == nil && odd.state == .idle && !session.hasPlayer)
        #expect(odd.attempts == 0 && odd.failures.isEmpty && session.stretch(from: place).isEnough && odd.holdsData)
        #expect(scene.films.ports == 1, "The port is open before anybody swipes")

        // The same pieces from a film of their own, read by Apple's reader: the picture is the first one of the piece
        let clip = try await PackagedClip("mkv-h264", type: "mkv", start: 2.6), film = try #require(Self.film(of: odd))
        try await clip.film.open()
        let first = try #require(await clip.film.description?.firstPiece), start = try #require(await film.description?.start)
        #expect(abs(place - start) < 0.002 && first > 0, "primed at \(place), the film begins at \(start) in piece \(first)")
        let file = try await clip.file(of: [first, first + 1])
        defer { try? FileManager.default.removeItem(at: file) }
        let asset = AVURLAsset(url: file), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let begin = try await track.load(.timeRange).start.seconds
        let picture = try #require(odd.picture.flatMap(Self.image))
        let near = Self.distance(picture, try await Self.picture(of: asset, at: begin))
        let far = Self.distance(picture, try await Self.picture(of: asset, at: begin + 1))
        #expect(near < 6 && near * 2 < far, "\(near) from its own picture, \(far) from the one a second later")

        // And its player begins there
        for _ in 0..<12 where scene.queue.current !== odd {
            scene.queue.advance()
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(scene.queue.current === odd)
        var began: Double?
        await eventually("plays") {
            if odd.isReady, began == nil { began = odd.lastReading?.time }
            return odd.isReady && scene.time > place + 0.3
        }
        #expect(odd.startTime == place && abs((began ?? -1) - place) < 0.25, "ready at \(String(describing: began))")
        #expect(odd.attempts == 0 && odd.session === session && scene.films.count == 1)
    }

    /// Where a piece begins between two keyframes, its first picture leans on earlier ones, and nobody can show it but a player.
    /// The film says so, and is then primed through a player.
    @Test func pieceBetweenKeyframes_givesNoPicture() async throws {
        let clip = try await PackagedClip("ts-keyframes-10s", type: "mp4")
        try await clip.film.build(from: 0)
        let beginning = try #require(try await clip.film.beginning(at: 0))
        let picture = try await PackagedPicture.decode(header: beginning.header, piece: beginning.piece, seconds: beginning.seconds)
        #expect(picture.image.width == 128 && picture.image.height == 96 && abs(picture.seconds) < 0.2)

        try await clip.film.build(from: 4.5)
        let between = try #require(try await clip.film.beginning(at: 4.5))
        #expect(throws: FirstPicture.Failure.noDecoder(0)) { _ = try PackagedPicture.parts(header: between.header, piece: between.piece) }
        await #expect(throws: FirstPicture.Failure.noDecoder(0)) { _ = try await clip.film.picture(at: 4.5) }
        #expect(FilmFailure(FirstPicture.Failure.noDecoder(0)) == .needsPlayer)
        await clip.film.close()
    }

    // MARK: - Sound

    /// The only sound of a film is of a kind that nobody here can read. The film is refused, so that the next way is tried: it never
    /// plays without its sound.
    @Test(arguments: [false, true]) func filmWhoseOnlySoundCannotBeUsed_isRefused(converts: Bool) async throws {
        var content = try Data(contentsOf: QueueTestClips.file("mkv-h264", type: "mkv"))
        let known = Data("A_AAC".utf8), place = try #require(content.range(of: known))
        content.replaceSubrange(place, with: Data("A_XYZ".utf8))
        let clip = try await PackagedClip("", type: "", content: content, converts: converts)
        do {
            try await clip.film.open()
            Issue.record("It opened, with \(String(describing: await clip.film.description?.sound))")
        } catch {
            guard case .notThisWay(let reason) = error as? PackagerError else { throw error }
            #expect(reason.contains("sound"), "\(reason)")
            #expect(FilmFailure(error) == .wrongMethod)
        }
        await clip.film.close()
    }

    // MARK: - The life of the app

    /// The user leaves in the middle of a packaged film and comes back. It goes on where it was, and nothing counts against it.
    @Test func packagedFilm_goesOnAfterTheAppWasAway() async throws {
        let scene = try await Self.scene("ts-keyframes-10s.mp4", names: ["odd"] + Self.good, methods: [.direct, .packagedCopy],
                                         sources: Self.stored(.packagedCopy))
        defer { scene.end() }
        scene.queue.start()
        await eventually("plays", within: 30) { scene.slot()?.isReady == true && scene.time > 1 }
        let odd = try #require(scene.slot()), session = try #require(odd.session)
        scene.leave()
        let left = scene.time
        try await Task.sleep(for: .seconds(2))
        #expect(abs(scene.time - left) < 0.3 && !scene.queue.isPlayingCurrent)
        scene.comeBack()
        await eventually("goes on", within: 15) { scene.queue.current === odd && odd.isReady && scene.time > left + 3 }
        #expect(odd.attempts == 0 && odd.failures.isEmpty && odd.tried.isEmpty && odd.source?.method == .packagedCopy)
        #expect(odd.session === session && !session.isEnded && scene.films.count == 1)
    }

    // MARK: - Converted films

    /// An AVI under the format word of an MP4 file, with pictures that no iPhone decodes. Copying is not enough for it.
    @Test(arguments: [false, true]) func oldAVI_playsOnlyWhenPicturesAreConverted(isOn: Bool) async throws {
        let methods: Set<PlaybackMethod> = isOn ? [.direct, .packagedCopy, .packagedConvert] : [.direct, .packagedCopy]
        let scene = try await Self.scene("avi-xvid.avi", names: ["odd"] + Self.good, methods: methods)
        defer { scene.end() }
        scene.queue.start()
        guard isOn else {
            await eventually("the file is given up", within: 60) { scene.slot()?.isUnavailable == true }
            #expect(scene.films.count == 0)
            return
        }
        await eventually("plays", within: 60) { scene.slot()?.isReady == true && scene.time > 0.5 }
        let odd = try #require(scene.slot()), film = try #require(Self.film(of: odd)), description = try #require(await film.description)
        #expect(scene.queue.current === odd && odd.source?.method == .packagedConvert && !odd.isUnavailable)
        #expect(description.container.contains("avi") && description.convertsPicture && description.sound != nil)
        let tracks = odd.player?.currentItem?.tracks ?? []
        #expect(tracks.contains { $0.assetTrack?.mediaType == .audio && $0.isEnabled } && odd.player?.isMuted == false, "It has its sound")
    }

    /// The same film under the name of an AVI, with the word that the Archive has for its pictures. The name is enough to know that
    /// no player reads it, so it is converted from the start, with nothing tried before and nothing counted against it.
    @Test func oldAVI_byItsName_isConvertedAtOnce() async throws {
        let file = ArchiveFile(name: "film.avi", format: "MPEG4", size: nil, length: nil)
        #expect(PlayableFileSelector.isPlayable(file), "The app offers it today")
        let scene = try await Self.scene("avi-xvid.avi", names: ["odd"] + Self.good, methods: [.direct, .packagedCopy, .packagedConvert], file: file)
        defer { scene.end() }
        scene.queue.start()
        await eventually("plays", within: 30) { scene.slot()?.isReady == true && scene.time > 0.5 }
        let odd = try #require(scene.slot())
        #expect(odd.sources.map(\.method) == [.packagedConvert])
        #expect(odd.source?.method == .packagedConvert && odd.attempts == 0 && odd.failures.isEmpty && odd.tried.isEmpty && !odd.isUnavailable)
        #expect(await Self.film(of: odd)?.description?.convertsPicture == true)
    }

    /// Ten old kinds in a list, one after the other as somebody swipes. One film converts at a time, and the others wait for their
    /// turn: none is passed over, none fails, and the video before and the one after stay prepared all the while.
    @Test func tenConvertedClips_inAList_noneIsSkipped_andTheNeighboursStayPrepared() async throws {
        let kinds = ["avi-msmpeg4.avi", "wmv1.wmv", "wmv2.wmv", "flv-h263.flv", "flv-vp6.flv", "mpeg1-ps.mpg", "mpeg2-ps.mpg", "mov-cinepak.mov",
                     "rm-rv10.rm", "theora-ogv.ogv"]
        let names = kinds.indices.map { "odd\($0)" }
        let scene = try await Self.scene(kinds[0], clips: Dictionary(uniqueKeysWithValues: zip(names, kinds)), names: names + Self.good,
                                         methods: [.direct, .packagedConvert], sources: Self.stored(.packagedConvert))
        defer { scene.end() }
        scene.queue.start()

        // A neighbour that was prepared and is not any more, while it is still a neighbour
        var prepared: Set<String> = [], lost: [String] = [], most = 0
        func watch() {
            let near = [scene.queue.behind.last, scene.queue.ahead.first].compactMap { $0 }
            for slot in near where slot.identifier.hasPrefix("odd") {
                if slot.isSwipeReady { prepared.insert(slot.identifier) } else if prepared.remove(slot.identifier) != nil { lost.append(slot.identifier) }
            }
            prepared.formIntersection(near.map(\.identifier))
        }
        func shows(_ name: String, from place: Double) async {
            await eventually("\(name) plays", within: 40) {
                watch()
                return scene.queue.current?.identifier == name && scene.queue.current?.isReady == true && scene.time > place
            }
            let slot = scene.queue.current
            #expect(slot?.source?.method == .packagedConvert && slot?.attempts == 0 && slot?.failures.isEmpty == true, "\(name)")
        }
        for (index, name) in names.enumerated() {
            await shows(name, from: 0.4)
            #expect(await Self.film(of: scene.queue.current)?.description?.convertsPicture == true, "\(kinds[index])")
            if index + 1 < names.count {
                await eventually("the one after \(name) is prepared", within: 40) {
                    watch()
                    return scene.queue.ahead.first?.isSwipeReady == true
                }
            }
            var converting = 0
            for slot in scene.queue.allSlots { if await Self.film(of: slot)?.converterBytes ?? 0 > 0 { converting += 1 } }
            most = max(most, converting)
            if index + 1 < names.count { scene.queue.advance() }
        }
        // And back, where everything was left as it was
        for name in names.dropLast().suffix(2).reversed() {
            scene.queue.goBack()
            await shows(name, from: 0.4)
        }
        #expect(lost.isEmpty, "Prepared neighbours that had to load again: \(lost)")
        #expect(most <= 1, "\(most) films kept a decoder and an encoder at the same time")
        #expect(scene.queue.allSlots.filter { $0.identifier.hasPrefix("odd") }.allSatisfy { !$0.isUnavailable && $0.failures.isEmpty && $0.attempts == 0 })

        scene.queue.endSession()
        await eventually("nothing is left of them") { scene.films.count == 0 && scene.films.converterNeeds == 0 }
    }

    /// The user leaves in the middle of a converted film, and the system takes the encoder away and gives none for a while.
    @Test func convertedFilm_goesOnAfterTheAppWasAway_withANewEncoder() async throws {
        let scene = try await Self.scene("flash-and-beep.wmv", names: ["odd"] + Self.good, methods: [.direct, .packagedConvert],
                                         sources: Self.stored(.packagedConvert))
        defer { scene.end() }
        scene.queue.start()
        await eventually("plays", within: 30) { scene.slot()?.isReady == true && scene.time > 1 }
        let odd = try #require(scene.slot()), session = try #require(odd.session), film = try #require(Self.film(of: odd))
        scene.leave()
        let left = scene.time
        for _ in 0..<250 where await film.converterBytes > 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await film.converterBytes == 0, "Nobody converts while the app is away")
        await film.loseEncoder(refusals: 3)
        try await Task.sleep(for: .seconds(1))
        #expect(abs(scene.time - left) < 0.3)

        scene.comeBack()

        await eventually("goes on", within: 20) { scene.queue.current === odd && odd.isReady && scene.time > left + 4 }
        #expect(odd.attempts == 0 && odd.failures.isEmpty && odd.tried.isEmpty && odd.source?.method == .packagedConvert)
        #expect(odd.session === session && !session.isEnded && scene.films.count == 1)
    }

    /// Converting takes memory beside the videos. The queues hear of it when the film is asked for, before anything is taken,
    /// and get it back when the film is gone.
    @Test func memoryForConverting_isReserved_beforeItIsTaken() async throws {
        let scene = try await FilmScene("flash-and-beep.wmv"), ledger = MemoryLedger()
        ledger.count(scene.films)
        let copied = try scene.session("copied", .packagedCopy)
        copied.retain()
        #expect(ledger.reserved == 0, "A film that is copied needs no converter")

        let session = try scene.session("converted", .packagedConvert)
        session.retain()
        #expect(ledger.reserved == Int64(PackagedFilm.usualConverterBytes), "At once, for a film of which nothing is known yet")
        _ = try await session.prepare(from: 0)
        // 128 by 96: far less than a usual film, in steps of 8 MB
        let room = Int64(PackagedFilm.converterRoom(width: 128, height: 96))
        await FilmScene.eventually("what this film can take") { ledger.reserved == (room + 7_999_999) / 8_000_000 * 8_000_000 }
        #expect(room > 16_000_000 && room < 18_000_000)
        #expect(PackagedFilm.converterRoom(width: 640, height: 480) < 36_000_000 && PackagedFilm.converterRoom(width: 3840, height: 2160) == PackagedFilm.mostConverterBytes)

        session.release()
        await FilmScene.eventually("given back") { ledger.reserved == 0 }
        copied.release()
        // No encoder now is like no memory: nothing against the film or the way
        #expect(FilmFailure(PackagerError.noEncoder) == .noResources && PlaybackFailure(film: PackagerError.noEncoder) == .noResources)
    }

    /// The part for the trim screen is made by a second film, which belongs to no session. What converting takes in it is the
    /// session's all the same: otherwise the memory that is announced for the film would stay announced in full while it is taken,
    /// and the queues would give up videos for it twice.
    @Test func clipOfAConvertedFilm_countsItsConverterForTheSession() async throws {
        let scene = try await FilmScene("flash-and-beep.wmv"), ledger = MemoryLedger()
        ledger.count(scene.films)
        let session = try scene.session("converted", .packagedConvert)
        session.retain()
        _ = try await session.prepare(from: 0)
        let film = try #require(session.film as? PackagedFilm)
        await FilmScene.eventually("a film in the stock rests when it is prepared") { await film.converterBytes == 0 }
        await session.measure()
        #expect(session.converter.held == 0 && session.converter.room == Int64(PackagedFilm.converterRoom(width: 128, height: 96)))

        let writing = Task { try await ClipFile.write(film, around: 6) }
        var held: Int64 = 0
        for _ in 0..<5000 where held == 0 && !writing.isCancelled {
            await session.measure()
            // Only the film of the clip converts now: they take turns, and the other one has let go
            if await film.converterBytes == 0 { held = session.converter.held }
            try await Task.sleep(for: .milliseconds(1))
        }
        let file = try await writing.value
        defer { try? FileManager.default.removeItem(at: file.url) }
        #expect(held > 0, "What the film of the clip took was counted nowhere")
        #expect(held <= session.converter.room)
        await FilmScene.eventually("given back with the clip") {
            await session.measure()
            return session.converter.held == 0
        }
        #expect(try await AVURLAsset(url: file.url).loadTracks(withMediaType: .video).count == 1)
        session.release()
        await FilmScene.eventually("nothing stays announced") { ledger.reserved == 0 }
    }

    /// The trim screen gets the converted pieces as an ordinary file, picture and sound.
    @Test func convertedFilm_isSavedFromItsPieces() async throws {
        let clip = try await PackagedClip("flash-and-beep", type: "wmv", converts: true)
        let file = try await ClipFile.write(clip.film, around: 6)
        defer { try? FileManager.default.removeItem(at: file.url) }
        let asset = AVURLAsset(url: file.url), seconds = try await asset.load(.duration).seconds
        #expect(abs(seconds - 12) < 0.5, "\(seconds) s, \(String(describing: file.seconds))")
        let pictures = try await asset.loadTracks(withMediaType: .video).count, sounds = try await asset.loadTracks(withMediaType: .audio).count
        #expect(pictures == 1 && sounds == 1)
        await clip.film.close()
    }

    // MARK: - Pictures

    static func image(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    static func picture(of asset: AVAsset, at seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 60_000)).image
    }

    /// How different two pictures are on average, of 255.
    static func distance(_ one: CGImage, _ other: CGImage) -> Double {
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
#endif
