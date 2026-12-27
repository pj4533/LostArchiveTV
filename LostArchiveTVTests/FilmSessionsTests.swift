import AVFoundation
import Foundation
import Network
import os
import Testing
@testable import LATV

extension QueueSuites {
    /// All stored films together: memory, the network, and the user who leaves and comes back.
    @MainActor @Suite(.timeLimit(.minutes(2))) struct FilmSessionsTests {
        // MARK: - Leaving and coming back

        @Test func background_closesThePorts_andTheSameOnesOpenAgain() async throws {
            let scene = try await FilmScene(), session = try scene.session()
            session.retain()
            defer { session.release() }
            let asset = try await session.asset()

            scene.films.suspend()
            await FilmScene.eventually("the port is closed") { await !FilmScene.isServed(asset.url) }
            await #expect { _ = try await session.asset() } throws: { FilmFailure($0) == .interrupted }
            let isBack = OSAllocatedUnfairLock(initialState: false)
            let waiting = Task { await scene.films.whenResumed(); isBack.withLock { $0 = true } }
            try await Task.sleep(for: .milliseconds(200))
            #expect(!isBack.withLock { $0 })

            await scene.films.resume()
            await waiting.value
            #expect(await FilmScene.isServed(asset.url))
            #expect(!session.needsNewAsset(asset))
            await scene.films.whenResumed()
        }

        /// The system gave the port to somebody else meanwhile.
        @Test func portThatIsLost_makesEveryItemNeedANewAsset() async throws {
            let scene = try await FilmScene(), session = try scene.session(), other = try scene.session("other")
            session.retain()
            other.retain()
            defer { session.release(); other.release() }
            let old = [try await session.asset(), try await session.asset()], untouched = try await other.asset()
            scene.films.suspend()
            await FilmScene.eventually("the port is closed") { await !FilmScene.isServed(old[0].url) }
            let thief = try await Self.take(try #require(old[0].url.port))
            defer { thief.cancel() }

            await scene.films.resume()

            #expect(old.allSatisfy { session.needsNewAsset($0) })
            #expect(!other.needsNewAsset(untouched))
            let new = try await session.reopened(at: 0)
            #expect(!session.needsNewAsset(new) && old.allSatisfy { session.needsNewAsset($0) })
            #expect(new.url.port != old[0].url.port)
            #expect(await FilmScene.isServed(new.url))
        }

        static func take(_ port: Int) async throws -> NWListener {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: UInt16(port))))
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { $0.cancel() }
            let isReady = OSAllocatedUnfairLock(initialState: false)
            listener.stateUpdateHandler = { if $0 == .ready { isReady.withLock { $0 = true } } }
            listener.start(queue: .global())
            await eventually("the port is taken") { isReady.withLock { $0 } }
            return listener
        }

        /// Leaving again before the return is complete must not leave the films running, nor anybody waiting for ever.
        @Test func quickChanges_endAsTheLastOne() async throws {
            let scene = try await FilmScene(), session = try scene.session()
            session.retain()
            defer { session.release() }
            let asset = try await session.asset()
            for _ in 0..<5 {
                scene.films.suspend()
                let coming = Task { await scene.films.resume() }
                await Task.yield()
                scene.films.suspend()
                await coming.value
            }
            scene.films.suspend()
            try await Task.sleep(for: .milliseconds(200))
            #expect(await !FilmScene.isServed(asset.url))
            let waiting = Task { await scene.films.whenResumed() }
            await scene.films.resume()
            await waiting.value
            #expect(await FilmScene.isServed(asset.url))
        }

        /// The item has moved. The film was given the old address, where nobody answers, and it is running, so whoever asks for it after
        /// a new lookup gets the same one.
        @Test func newAddresses_reachAFilmThatIsRunning() async throws {
            let scene = try await FilmScene(), old = try await RangeServer(Data(count: 10)) { _ in .status(503) }
            let file = ArchiveFile(name: "film.mp4", format: nil, size: nil, length: nil)
            func session(_ mirrors: [URL]) throws -> FilmSession {
                try #require(scene.films.session(for: FilmSource(file: file, method: .indexed, mirrors: mirrors), identifier: "item"))
            }
            let film = try session([old.url()])
            film.retain()
            let opened = Task { try await film.asset() }
            await FilmScene.eventually("asks the old server") { !old.requests.isEmpty }

            #expect(try session([scene.web.url()]) === film)
            let isOpen = OSAllocatedUnfairLock(initialState: false)
            Task { if (try? await opened.value) != nil { isOpen.withLock { $0 = true } } }
            await FilmScene.eventually("opens from the new one") { isOpen.withLock { $0 } }
            #expect(!scene.web.requests.isEmpty)

            film.release()
            opened.cancel()
            await FilmScene.eventually("nothing is left of it") { await scene.store.latest.isEmpty }
        }

        @Test func whoeverWaitsForTheReturn_canGiveUp() async throws {
            let scene = try await FilmScene()
            scene.films.suspend()
            let waiting = Task { await scene.films.whenResumed() }
            try await Task.sleep(for: .milliseconds(100))
            waiting.cancel()
            await waiting.value
        }

        /// An export goes on after the user has left.
        @Test func hold_keepsTheStoreRunning_butNotThePorts() async throws {
            let scene = try await FilmScene(), session = try scene.session()
            session.retain()
            defer { session.release() }
            let asset = try await session.asset(), hold = scene.films.holdOpen()
            scene.films.suspend()
            await FilmScene.eventually("the port is closed") { await !FilmScene.isServed(asset.url) }
            #expect(await !scene.store.isSuspended)
            hold.release()
            await FilmScene.eventually("the store rests") { await scene.store.isSuspended }

            // Forgotten holds end by themselves
            var second: FilmSessions.Hold? = scene.films.holdOpen()
            await FilmScene.eventually("the store runs") { await !scene.store.isSuspended }
            #expect(second != nil)
            second = nil
            await FilmScene.eventually("the store rests again") { await scene.store.isSuspended }
        }

        // MARK: - Memory

        @Test func budget_isTheLimitOfTheStore() async throws {
            let scene = try await FilmScene(content: RangeServer.content(2_000_000)), session = try scene.session()
            session.retain()
            defer { session.release() }
            let film = scene.web.content.count
            _ = try await scene.store.bytes(0..<Int64(film), of: session.file)
            await eventually("counted") { scene.films.storeBytes == film }

            scene.films.setBudget(2_000_000)
            await FilmScene.eventually("the limit is there") { await scene.store.memory.limit == 500_000 }
            #expect(await scene.store.memoryBytes <= 500_000)
            scene.films.setBudget(1_000_000_000)
            await FilmScene.eventually("never more than its own") { await scene.store.memory.limit == 48_000_000 }
        }

        @Test func lowerLimit_letsTheOldestBlocksGo() {
            var memory = BlockMemory(limit: 100)
            for index in 0..<4 { memory.insert(Data(count: 25), index, of: "film") }
            _ = memory.block(0, of: "film")
            memory.setLimit(50)
            #expect(memory.bytes == 50 && memory.contains(0, of: "film") && memory.contains(3, of: "film"))
            memory.setLimit(50, beside: 10)
            #expect(memory.bytes == 25)
        }

        @Test func warning_keepsThePiecesOfFilmsWithAPlayer() async throws {
            let scene = try await FilmScene(), played = try scene.session("played"), idle = try scene.session("idle")
            played.retain()
            idle.retain()
            defer { played.release(); idle.release() }
            _ = try await played.prepare(from: 0)
            _ = try await idle.prepare(from: 0)
            #expect(scene.films.heldBytes == played.heldBytes + idle.heldBytes)
            let item = AVPlayerItem(asset: try await played.asset())

            scene.films.memoryIsTight()

            await eventually("dropped") { idle.heldBytes == 0 }
            #expect(played.heldBytes > 0)
            #expect(await scene.store.memoryBytes == 0)
            // It is still a film that can be played
            #expect(try await idle.prepare(from: 0).picture != nil)
            withExtendedLifetime(item) {}
        }

        /// The queue reads the figure, and it changes while a player loads.
        @Test func heldBytes_followThePlayer() async throws {
            let scene = try await FilmScene("carried-long-sound.mp4"), session = try scene.session()
            session.retain()
            defer { session.release() }
            let item = AVPlayerItem(asset: try await session.asset()), player = AVPlayer(playerItem: item)
            await eventually("loaded") { session.stretch(from: 0).isEnough }
            await eventually("counted", within: 3) { session.heldBytes > 0 }
            player.replaceCurrentItem(with: nil)
        }

        // MARK: - The network

        /// Once for the app, and only when there are stored films.
        @Test func networkChange_reachesTheStore() async throws {
            let (conditions, change) = AsyncStream<NetworkConditions>.makeStream()
            let scene = try await FilmScene(conditions: conditions, script: { $0.number == 0 ? .silence : .content }), session = try scene.session()
            session.retain()
            defer { session.release() }
            change.yield(NetworkConditions())
            let opening = Task { try await session.asset() }
            await eventually("asked") { scene.web.requests.count == 1 }
            let began = ProcessInfo.processInfo.systemUptime
            // The request of the old network is dead. Without a word, the store waits ten seconds for it
            change.yield(NetworkConditions(isExpensive: true))
            _ = try await opening.value
            #expect(ProcessInfo.processInfo.systemUptime - began < 3)
        }
    }
}
