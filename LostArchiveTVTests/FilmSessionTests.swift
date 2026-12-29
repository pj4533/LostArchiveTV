import AVFoundation
import Foundation
import ImageIO
import Network
import os
import Testing
import VideoToolbox
@testable import LATV

/// Films from a web server on this machine, with a store, a media server and sessions of their own.
@MainActor
struct FilmScene {
    let web: RangeServer
    let store = RangeStore(throttle: ArchiveThrottle(), disk: nil, cookie: { nil })
    let films: FilmSessions

    init(_ name: String = "carried-aac.mp4", content: Data? = nil, conditions: AsyncStream<NetworkConditions> = AsyncStream { _ in },
         pace: Int? = nil, pieceBytes: Int? = nil, script: @escaping RangeServer.Script = { _ in .content }) async throws {
        let parts = name.split(separator: ".").map(String.init)
        web = try await RangeServer(try content ?? Data(contentsOf: QueueTestClips.file(parts[0], type: parts[1])), pace: pace, script: script)
        films = FilmSessions(store: store, server: MediaServer(), conditions: { conditions }, pieceBytes: pieceBytes)
    }

    func source(_ method: PlaybackMethod = .indexed, size: Int? = nil) throws -> FilmSource {
        FilmSource(file: ArchiveFile(name: "film.mp4", format: nil, size: size.map(String.init), length: nil), method: method, mirrors: [try web.url()])
    }

    func session(_ item: String = "item", _ method: PlaybackMethod = .indexed) throws -> FilmSession {
        try #require(films.session(for: try source(method), identifier: item))
    }

    static func isServed(_ url: URL) async -> Bool {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        return (try? await session.data(from: url)) != nil
    }

    /// Waits for something that has to be asked for.
    static func eventually(_ what: Comment, within seconds: Double = 10, sourceLocation: SourceLocation = #_sourceLocation,
                           _ condition: () async -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(await condition(), what, sourceLocation: sourceLocation)
    }
}

extension QueueSuites {
    /// What a slot, a list row or the trim screen gets when it wants to play a stored film.
    @MainActor @Suite(.timeLimit(.minutes(2))) struct FilmSessionTests {
        // MARK: - Owners

        @Test func twoOwners_oneFilm_endsWithTheLast() async throws {
            let scene = try await FilmScene()
            let first = try scene.session(), second = try scene.session()
            #expect(first === second)
            first.retain()
            second.retain()
            let one = try await first.asset(), other = try await second.asset()
            #expect(one !== other && one.url == other.url)
            #expect(scene.films.count == 1 && scene.films.ports == 1)

            first.release()
            try await Task.sleep(for: .milliseconds(300))
            #expect(await FilmScene.isServed(one.url))
            #expect(!second.isEnded)

            second.release()
            #expect(scene.films.count == 0)
            await FilmScene.eventually("the port is closed") { await !FilmScene.isServed(one.url) }
            await FilmScene.eventually("the store has let go") { await scene.store.memoryBytes == 0 }
            await #expect(throws: CancellationError.self) { _ = try await second.asset() }
        }

        @Test func differentFilms_haveSessionsAndPortsOfTheirOwn() async throws {
            let scene = try await FilmScene()
            let first = try scene.session("one"), second = try scene.session("two")
            #expect(first !== second)
            #expect(try await first.asset().url != second.asset().url)
            #expect(scene.films.ports == 2)
            // A fresh lookup says that the file was replaced
            let replaced = try #require(scene.films.session(for: try scene.source(size: 1000), identifier: "one"))
            #expect(replaced !== first)
        }

        @Test func filmAfterItsEnd_isANewOne_andKeepsItsBytes() async throws {
            let scene = try await FilmScene(), old = try scene.session()
            old.retain()
            _ = try await old.prepare(from: 0)
            old.release()
            let new = try scene.session()
            new.retain()
            #expect(new !== old)
            let requests = scene.web.requests.count
            // Longer than the store needs to forget a film that nobody has
            try await Task.sleep(for: .milliseconds(900))
            _ = try await new.prepare(from: 0)
            #expect(scene.web.requests.count == requests)
            new.release()
        }

        /// Someone forgot to give it back.
        @Test func sessionThatNobodyKeeps_givesItsPortBack() async throws {
            let scene = try await FilmScene()
            var session: FilmSession? = try scene.session()
            session?.retain()
            let url = try #require(try await session?.asset()).url
            #expect(await FilmScene.isServed(url))
            session = nil
            await FilmScene.eventually("the port is closed") { await !FilmScene.isServed(url) }
            #expect(scene.films.count == 0)
        }

        @Test func methodThatIsNotInThisBuild_hasNoSession() async throws {
            let scene = try await FilmScene()
            #expect(scene.films.session(for: try scene.source(.direct), identifier: "item") == nil)
            #expect(scene.films.session(for: try scene.source(.transport), identifier: "item") == nil)
            #expect((scene.films.session(for: try scene.source(.packagedCopy), identifier: "item") != nil) == PackagerLibrary.isIncluded)
        }

        // MARK: - Preparing

        /// The picture of a slot that has no player yet is the one its player shows later, from what is there.
        @Test(arguments: [(0, 0), (9.3, 8)]) func prepare_givesPictureAndPlace_withoutAPlayer(from place: Double, keyframe: Double) async throws {
            let scene = try await FilmScene("ordinary.mp4"), session = try scene.session()
            session.retain()
            defer { session.release() }

            let start = try await session.prepare(from: place)

            #expect(abs(start.time - keyframe) < 0.002)
            #expect(session.stretch(from: start.time).isEnough)
            #expect(session.serverID != nil, "The port is open before anybody swipes")
            #expect(!session.hasPlayer)
            #expect(start.bytes > 0 && start.bytes == session.heldBytes)
            let picture = try #require(start.picture.flatMap(Self.image))
            let requests = scene.web.requests.count

            // Only now there is a player
            let item = AVPlayerItem(asset: try await session.asset()), player = AVPlayer(playerItem: item)
            FilmSession.configure(item, rate: 1)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            item.add(output)
            await eventually("ready") { session.isReady(SlotReadiness.Snapshot(item: item), at: start.time) }
            let shown = try await Self.picture(of: item, output, at: start.time)
            let other = try await Self.picture(of: item, output, at: start.time + 1)
            let near = Self.distance(picture, shown), far = Self.distance(picture, other)
            #expect(near < 4 && near * 2 < far, "\(near) from its own picture, \(far) from the one a second later")
            #expect(session.hasPlayer)
            #expect(scene.web.requests.count == requests, "Nothing had to be loaded again")
            player.replaceCurrentItem(with: nil)
        }

        /// AVPlayer has a decoder for it, and nobody else gets it.
        @Test func pictureWithoutADecoder_needsAPlayer() async throws {
            let scene = try await FilmScene("carried-mpeg4.mp4"), session = try scene.session()
            session.retain()
            defer { session.release() }
            do {
                #expect(try await session.prepare(from: 0).picture != nil, "This device has a decoder")
            } catch {
                #expect(FilmFailure(error) == .needsPlayer)
                #expect(session.stretch(from: 0).isEnough)
            }
        }

        @Test func turnedPicture_isNotShown() throws {
            let context = try #require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let image = try #require(context.makeImage()), size = CGSize(width: 64, height: 48)
            func data(_ turn: CGAffineTransform) -> Data? { VideoPicture.data(from: FirstPicture(image: image, size: size, transform: turn, seconds: 0)) }
            #expect(data(.identity) != nil)
            #expect(data(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 64, ty: 48)) == nil)
            #expect(data(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 48, ty: 0)) == nil)
        }

        /// The first one waits for a server that says nothing. The second one is no longer wanted.
        @Test func whoWaitsForItsTurn_canGiveUp() async throws {
            let isSilent = OSAllocatedUnfairLock(initialState: true)
            let scene = try await FilmScene(script: { _ in isSilent.withLock { $0 } ? .silence : .content }), session = try scene.session()
            session.retain()
            let first = Task { try await session.prepare(from: 0) }
            await eventually("asked") { !scene.web.requests.isEmpty }
            let second = Task { try await session.prepare(from: 0) }
            try await Task.sleep(for: .milliseconds(100))
            second.cancel()
            let began = ProcessInfo.processInfo.systemUptime
            await #expect(throws: CancellationError.self) { _ = try await second.value }
            #expect(ProcessInfo.processInfo.systemUptime - began < 0.5)
            #expect(session.isStarved(at: 0))

            // The end of the session is the end for everybody who still waits
            session.release()
            await #expect(throws: CancellationError.self) { _ = try await first.value }
            #expect(session.serverID == nil)
        }

        // MARK: - Renewal

        @Test func renewal_waitsForMissingBytes_andGivesAVerdictOnlyWithThem() async throws {
            let isSilent = OSAllocatedUnfairLock(initialState: true)
            let scene = try await FilmScene(script: { _ in isSilent.withLock { $0 } ? .status(503) : .content }), session = try scene.session()
            session.retain()
            defer { session.release() }
            // Two items of the same film, both without data. The second one finds everything loaded when its turn comes
            let first = Task { try await session.renewal(after: nil, at: 0) }, second = Task { try await session.renewal(after: nil, at: 0) }
            try await Task.sleep(for: .milliseconds(500))
            isSilent.withLock { $0 = false }
            #expect(try await first.value != nil)
            #expect(try await second.value != nil)
            #expect(try await session.renewal(after: CocoaError(.coderInvalidValue), at: 0) == nil, "The bytes are not to blame any more")
            #expect(session.stretch(from: 0).isEnough)
            _ = try await session.reopened(at: 0)
        }

        // MARK: - Failures

        @Test func failureMapping() throws {
            let address = try #require(URL(string: "https://archive.org/a")), other = try #require(URL(string: "https://archive.org/b"))
            let table: [(any Error, FilmFailure)] = [
                (MP4Error.cut("x"), .wrongMethod), (MP4Error.unsupported("x"), .wrongMethod), (MP4Error.damaged("x"), .wrongMethod),
                (RangeStoreError.refused([address: 404, other: 410]), .fileMissing),
                (RangeStoreError.refused([address: 404, other: 403]), .refused(403)),
                (RangeStoreError.refused([address: 416, other: 401]), .refused(401)),
                (RangeStoreError.changed(size: 5), .replaced),
                (RangeStoreError.outside(size: 5), .fileMissing), (RangeStoreError.noAddress, .fileMissing),
                (MediaServer.Failure.suspended, .interrupted), (MediaPort.Failure.closed, .interrupted), (CancellationError(), .interrupted),
                (FirstPicture.Failure.noDecoder(-1), .needsPlayer), (FirstPicture.Failure.notDecoded(-1), .decodeFailed),
                (CocoaError(.fileNoSuchFile), .unknown("NSCocoaErrorDomain_4")),
            ]
            for (error, failure) in table { #expect(FilmFailure(error) == failure, "\(error)") }
            #if canImport(Packager)
            #expect(FilmFailure(PackagerError.notThisWay("x")) == .wrongMethod)
            #expect(FilmFailure(PackagerError.broken("x")) == .wrongMethod)
            #expect(FilmFailure(PackagerError.noMemory) == .noResources)
            #endif
        }

        /// The errors that a session really ends with.
        @Test func failuresOfRealFilms() async throws {
            let missing = try await FilmScene(script: { _ in .status(404) }), lost = try missing.session()
            await #expect { _ = try await lost.prepare(from: 0) } throws: { FilmFailure($0) == .fileMissing }
            let other = try await FilmScene("flv-h264.flv"), flash = try other.session()
            await #expect { _ = try await flash.prepare(from: 0) } throws: { FilmFailure($0) == .wrongMethod }
        }

        // MARK: - Addresses

        /// In a test of the swiping, one server on this Mac stands for all of the Archive.
        @Test func fixedFeed_sendsTheStoreToTheLocalServer() async throws {
            let web = try await RangeServer(RangeServer.content(1000)), local = try web.url("local")
            let film = ArchiveFile(name: "a film.mp4", format: nil, size: "1000", length: nil)
            let metadata = ArchiveMetadata(files: [film], metadata: nil, server: "ia800302.us.archive.org", dir: "/0/items/item")

            let file = StoreFile(identifier: "item", file: film, metadata: metadata) { local.appending(path: $0.lastPathComponent) }

            #expect(file.mirrors == [local.appending(path: "a film.mp4")], "The same place is asked once")
            #expect(file.resized(to: 999).mirrors == file.mirrors)
            let store = RangeStore(throttle: ArchiveThrottle(), disk: nil, cookie: { nil })
            #expect(try await store.bytes(0..<1000, of: file) == web.content)
            #expect(web.requests.map(\.path) == ["/local/a%20film.mp4"])
        }

        // MARK: - Pictures

        private static func image(_ data: Data) -> CGImage? {
            CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        }

        private static func picture(of item: AVPlayerItem, _ output: AVPlayerItemVideoOutput, at seconds: Double) async throws -> CGImage {
            _ = await item.seek(to: CMTime(seconds: seconds, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero)
            var shown: CVPixelBuffer?
            await eventually("a picture") {
                var time = CMTime.invalid
                shown = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &time)
                return shown != nil && abs(time.seconds - seconds) < 0.11
            }
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(try #require(shown), options: nil, imageOut: &image)
            return try #require(image)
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
