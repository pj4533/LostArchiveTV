import Foundation
import Testing
@testable import LATV

extension QueueSuites {
/// The byte store against real servers on this machine that misbehave.
@Suite(.timeLimit(.minutes(1)))
struct RangeStoreTests {
    private static let block = Int(RangeStore.blockBytes)

    /// Impatient, so that the tests are quick. Not too much: while the whole suite starts, an answer can take over a second.
    private static var quick: RangeStore.Configuration {
        var configuration = RangeStore.Configuration()
        configuration.silence = 3
        configuration.silenceAlone = 3
        configuration.delays = [0, 0.1, 0.2, 0.4]
        return configuration
    }

    private static func store(_ configuration: RangeStore.Configuration = quick, throttle: ArchiveThrottle = ArchiveThrottle(),
                              disk: DiskCache? = nil, cookie: String? = nil) -> RangeStore {
        RangeStore(configuration: configuration, throttle: throttle, disk: disk, cookie: { cookie })
    }

    private static func file(_ mirrors: [URL], item: String = "item", size: Int? = nil) -> StoreFile {
        StoreFile(identifier: item, name: "film.mp4", mirrors: mirrors, size: size.map(Int64.init))
    }

    private static func until(_ seconds: Double = 5, _ condition: () async -> Bool) async throws -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < end {
            if await condition() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    // MARK: - Bytes

    @Test("Ranges give exactly their bytes", arguments: [true, false])
    func anyRange_isExact(sizeIsKnown: Bool) async throws {
        let content = RangeServer.content(3 * Self.block + 1000)
        let server = try await RangeServer(content)
        let store = Self.store()
        let file = Self.file([try server.url()], size: sizeIsKnown ? content.count : nil)

        let edges = [0..<1, 0..<content.count, (Self.block - 1)..<(Self.block + 1), Self.block..<(2 * Self.block),
                     (content.count - 1)..<content.count, 700_000..<700_100]
        for range in edges.shuffled() {
            let bytes = try await store.bytes(Int64(range.lowerBound)..<Int64(range.upperBound), of: file)
            #expect(bytes == content.subdata(in: range), "\(range)")
        }
        #expect(try await store.size(of: file) == Int64(content.count))
        #expect(server.sentBytes == content.count, "Nothing is loaded twice")
    }

    @Test func rangeBehindTheEnd_givesWhatThereIs_andNothingThereIsAnError() async throws {
        let content = RangeServer.content(1000)
        let server = try await RangeServer(content)
        let store = Self.store()
        let file = Self.file([try server.url()])

        #expect(try await store.bytes(900..<5000, of: file) == content.suffix(100))
        await #expect(throws: RangeStoreError.outside(size: 1000)) { try await store.bytes(1000..<1001, of: file) }
        // Also when the end was not known before, and a server says it with status 416
        let other = Self.file([try server.url()], item: "other")
        await #expect(throws: RangeStoreError.outside(size: 1000)) { try await store.bytes(600_000..<600_001, of: other) }
    }

    @Test func readersOfTheSameBlocks_shareOneRequest() async throws {
        let content = RangeServer.content(2 * Self.block)
        let server = try await RangeServer(content, delay: 0.1)
        let store = Self.store()
        let file = Self.file([try server.url()], size: content.count)

        let results = try await withThrowingTaskGroup(of: Bool.self) { group in
            for index in 0..<10 {
                group.addTask {
                    try await store.bytes(Int64(index)..<Int64(content.count), of: file) == content.subdata(in: index..<content.count)
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(results == Array(repeating: true, count: 10))
        #expect(server.requests.count == 1)
    }

    /// The index of a film is read in small parts. Waiting for whole blocks would cost a second each on a slow line.
    @Test func smallRange_comesBeforeItsBlockIsComplete() async throws {
        let content = RangeServer.content(Self.block)
        let server = try await RangeServer(content, pace: 100_000)
        let store = Self.store()
        let began = ProcessInfo.processInfo.systemUptime
        let bytes = try await store.bytes(0..<10_000, of: Self.file([try server.url()], size: content.count))
        #expect(bytes == content.prefix(10_000))
        #expect(ProcessInfo.processInfo.systemUptime - began < 1.5, "The whole block takes 2.6 s")
    }

    // MARK: - Trouble

    @Test func brokenConnectionAnd503InTheMiddle_giveTheExactBytes_andNothingTwice() async throws {
        let content = RangeServer.content(3 * Self.block)
        let server = try await RangeServer(content) { request in
            switch request.number {
            case 0: .cut(300_000)
            case 1, 2: .status(503)
            case 3: .cut(200_001)
            default: .content
            }
        }
        let store = Self.store()
        let file = Self.file([try server.url()], size: content.count)
        #expect(try await store.bytes(0..<Int64(content.count), of: file) == content)

        #expect(server.requests.map(\.range.lowerBound) == [0, 300_000, 300_000, 300_000, 500_001])
        let counts = await store.counts(of: file)
        #expect(counts.network == Int64(content.count))
        #expect(server.sentBytes == content.count)
    }

    @Test func silentServer_isLeftForTheOther_withWhatItSent() async throws {
        let content = RangeServer.content(2 * Self.block)
        let silent = try await RangeServer(content) { _ in .stop(100_000) }
        let good = try await RangeServer(content)
        let store = Self.store()
        let file = Self.file([try silent.url(), try good.url()], size: content.count)
        let began = ProcessInfo.processInfo.systemUptime
        #expect(try await store.bytes(0..<Int64(content.count), of: file) == content)
        #expect(ProcessInfo.processInfo.systemUptime - began < 8, "It waits for three seconds of silence, and not for the system's minute")
        #expect(silent.requests.count == 1)
        #expect(good.requests.map(\.range) == [100_000..<content.count])
    }

    /// What the store usually gets, from three files on a server.
    private static func learnTheUsual(_ store: RangeStore, from server: RangeServer, bytes: Int) async throws {
        for number in 0..<3 {
            let file = StoreFile(identifier: "usual\(number)", name: "film.mp4", mirrors: [try server.url("download/usual\(number)/film.mp4")],
                                 size: Int64(bytes))
            _ = try await store.bytes(0..<Int64(bytes), of: file)
        }
    }

    /// Some servers of the Archive send a twentieth of what the others do and never fall silent. A few films on one of them kept
    /// most connections busy for minutes, and everything else waited behind them.
    @Test func serverThatSendsFarLessThanUsual_isLeftForTheOther_withWhatItSent() async throws {
        let content = RangeServer.content(4 * Self.block)
        let slow = try await RangeServer(content, pace: 30_000)
        let good = try await RangeServer(content)
        var configuration = Self.quick
        configuration.lateAfter = 1
        let store = Self.store(configuration)
        try await Self.learnTheUsual(store, from: good, bytes: content.count)
        let before = good.requests.count

        let file = Self.file([try slow.url(), try good.url()], size: content.count)
        let began = ProcessInfo.processInfo.systemUptime
        #expect(try await store.bytes(0..<Int64(content.count), of: file) == content)
        #expect(ProcessInfo.processInfo.systemUptime - began < 8, "The slow server alone takes more than half a minute")
        #expect(slow.requests.count == 1)
        let rest = good.requests.dropFirst(before)
        #expect(rest.count == 1)
        // Nothing of what the slow one sent is asked for again
        #expect((rest.first?.range.lowerBound ?? 0) > 20_000)

        // And the next film begins with the other server
        let next = StoreFile(identifier: "next", name: "film.mp4", mirrors: [try slow.url("download/next/film.mp4"), try good.url("download/next/film.mp4")],
                             size: Int64(content.count))
        #expect(try await store.bytes(0..<Int64(content.count), of: next) == content)
        #expect(slow.requests.count == 1)
    }

    /// Nothing has loaded since the launch, so nothing is usual yet. The first film is the one on screen: a long one was black for
    /// eleven seconds, because its first server was asked for everything.
    @Test func serverThatSendsNextToNothing_isLeft_alsoByTheFirstFilm() async throws {
        let content = RangeServer.content(4 * Self.block)
        let slow = try await RangeServer(content, pace: 30_000), good = try await RangeServer(content), store = Self.store()
        let file = Self.file([try slow.url(), try good.url()], size: content.count)
        let began = ProcessInfo.processInfo.systemUptime
        #expect(try await store.bytes(0..<Int64(content.count), of: file, priority: .current) == content)
        #expect(ProcessInfo.processInfo.systemUptime - began < 5, "The slow server alone takes more than half a minute")
        #expect(slow.requests.count == 1 && good.requests.count == 1)
    }

    /// The same for its index, which is read in small parts.
    @Test func smallReads_leaveAServerThatAnswersLate_alsoForTheFirstFilm() async throws {
        let content = RangeServer.content(3_000_000)
        let late = try await RangeServer(content, delay: 2), good = try await RangeServer(content), store = Self.store()
        let file = Self.file([try late.url(), try good.url()], size: content.count)
        for start in stride(from: 0, to: 2_800_000, by: 400_000) {
            let range = Int64(start)..<Int64(start + 700)
            #expect(try await store.exactBytes(range, of: file, priority: .current) == content.subdata(in: start..<start + 700))
        }
        #expect(late.requests.count == 1 && good.requests.count == 6)
    }

    /// A slow line from the beginning: whoever is asked is late. That must not become a change of server for every request.
    @Test func slowLine_isLearned() async throws {
        let content = RangeServer.content(Self.block)
        let first = try await RangeServer(content, pace: 80_000), second = try await RangeServer(content, pace: 80_000), store = Self.store()
        for number in 0..<6 {
            let file = StoreFile(identifier: "film\(number)", name: "film.mp4", mirrors: [try first.url("download/film\(number)/film.mp4"),
                                 try second.url("download/film\(number)/film.mp4")], size: Int64(content.count))
            #expect(try await store.bytes(0..<Int64(content.count), of: file, priority: .current) == content)
        }
        #expect(first.requests.count + second.requests.count <= 9, "\(first.requests.count) and \(second.requests.count)")
    }

    /// On a slow line every server is slow. Changing would bring nothing and cost a new connection each time.
    @Test func serverThatIsAsSlowAsTheOthers_isKept() async throws {
        let content = RangeServer.content(Self.block)
        let first = try await RangeServer(content, pace: 150_000)
        let second = try await RangeServer(content, pace: 150_000)
        var configuration = Self.quick
        configuration.lateAfter = 0.5
        let store = Self.store(configuration)
        try await Self.learnTheUsual(store, from: second, bytes: content.count)
        let before = second.requests.count

        let file = Self.file([try first.url(), try second.url()], size: content.count)
        #expect(try await store.bytes(0..<Int64(content.count), of: file) == content)
        #expect(first.requests.count == 1)
        #expect(second.requests.count == before)
    }

    /// With one address there is nowhere to go, however slow it is.
    @Test func onlyServer_isKept_howeverSlow() async throws {
        let content = RangeServer.content(Self.block)
        let good = try await RangeServer(content)
        let slow = try await RangeServer(content, pace: 60_000)
        var configuration = Self.quick
        configuration.lateAfter = 0.5
        let store = Self.store(configuration)
        try await Self.learnTheUsual(store, from: good, bytes: content.count)

        let file = Self.file([try slow.url()], size: content.count)
        #expect(try await store.bytes(0..<Int64(content.count), of: file) == content)
        #expect(slow.requests.count == 1)
    }

    /// The index of a film is read in a dozen small pieces, one after the other. A server that takes seconds for each answer is
    /// found once, and the others answer the rest.
    @Test func smallReads_leaveAServerThatAnswersLate() async throws {
        let content = RangeServer.content(3_000_000)
        let late = try await RangeServer(content, delay: 1.5)
        let good = try await RangeServer(content)
        let store = Self.store()
        let usual = Self.file([try good.url("download/usual/film.mp4")], item: "usual", size: content.count)
        for start in [0, 400_000, 800_000, 1_200_000] {
            _ = try await store.exactBytes(Int64(start)..<Int64(start + 700), of: usual, priority: .stock)
        }
        let before = good.requests.count

        let file = Self.file([try late.url(), try good.url()], size: content.count)
        for start in stride(from: 0, to: 2_800_000, by: 400_000) {
            let range = Int64(start)..<Int64(start + 700)
            #expect(try await store.exactBytes(range, of: file, priority: .stock) == content.subdata(in: start..<start + 700))
        }
        #expect(late.requests.count == 1)
        #expect(good.requests.count == before + 6)
    }

    @Test func serverThatSaysNothingForAWhile_neverFailsTheReader() async throws {
        let content = RangeServer.content(1000)
        let server = try await RangeServer(content) { $0.number < 2 ? .silence : .content }
        let store = Self.store()
        #expect(try await store.bytes(0..<1000, of: Self.file([try server.url()])) == content)
        #expect(server.requests.count == 3)
    }

    @Test func tooManyRequests_slowsEveryFilm_andFailsNone() async throws {
        let content = RangeServer.content(4 * Self.block)
        let server = try await RangeServer(content, delay: 0.05) { request in
            request.number == 0 ? .status(429, ["Retry-After": "1"]) : .content
        }
        let throttle = ArchiveThrottle()
        let store = Self.store(throttle: throttle)
        let mirror = try server.url()
        // The first one is told off, then four films ask together
        let first = Task { try await store.bytes(0..<1000, of: Self.file([mirror], item: "0", size: content.count)) }
        try #require(try await Self.until { await throttle.state == .slowed })
        let told = ProcessInfo.processInfo.systemUptime
        let results = try await withThrowingTaskGroup(of: Bool.self) { group in
            for index in 1...4 {
                let file = Self.file([mirror], item: "\(index)", size: content.count)
                group.addTask { try await store.bytes(0..<Int64(content.count), of: file, priority: .current) == content }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(try await first.value == content.prefix(1000))
        #expect(results == Array(repeating: true, count: 4))
        let next = try #require(server.requests.dropFirst().first)
        #expect(next.at - told > 0.8, "Nobody asks before the time the server named")
        #expect(server.mostOpen == 1, "After it, one at a time")
    }

    /// The index of a long film is hundreds of small reads.
    @Test func smallReads_goToTheOtherServer_whileTheFirstWantsAPause() async throws {
        let content = RangeServer.content(3_000_000)
        let first = try await RangeServer(content) { _ in .status(503, ["Retry-After": "40"]) }
        let second = try await RangeServer(content)
        let store = Self.store(), file = Self.file([try first.url(), try second.url()], size: content.count)

        let began = ProcessInfo.processInfo.systemUptime
        for start in stride(from: 0, to: 2_800_000, by: 200_000) {
            let range = start..<(start + 700)
            #expect(try await store.exactBytes(Int64(start)..<Int64(start + 700), of: file, priority: .stock) == content.subdata(in: range))
        }
        #expect(ProcessInfo.processInfo.systemUptime - began < 10)
        #expect(first.requests.count == 1, "It is left alone")
        #expect(second.sentBytes < 1_000_000, "Only the read that found the trouble may load blocks")
    }

    /// Without an answer it takes the time limit to see that something is wrong. Once has to be enough.
    @Test func smallReads_findASilentServerOnlyOnce() async throws {
        let content = RangeServer.content(3_000_000)
        let first = try await RangeServer(content) { _ in .silence }
        let second = try await RangeServer(content)
        var configuration = Self.quick
        configuration.silence = 1
        let store = Self.store(configuration), file = Self.file([try first.url(), try second.url()], size: content.count)
        for start in stride(from: 0, to: 2_800_000, by: 400_000) {
            _ = try await store.exactBytes(Int64(start)..<Int64(start + 700), of: file, priority: .stock)
        }
        #expect(first.requests.count == 1)
    }

    @Test func pageAboutTrouble_isNotTakenForTheFilm() async throws {
        let content = RangeServer.content(1000)
        let server = try await RangeServer(content) { request in
            request.number < 2 ? .status(200, ["Content-Type": "text/html"], "<html>Down for maintenance</html>") : .content
        }
        let store = Self.store()
        #expect(try await store.bytes(0..<1000, of: Self.file([try server.url()])) == content)
    }

    @Test func serverWithoutRanges_isUsedForTheBeginningOnly() async throws {
        let content = RangeServer.content(2 * Self.block)
        let whole = try await RangeServer(content) { _ in .whole }
        let good = try await RangeServer(content)
        let store = Self.store()
        let file = Self.file([try whole.url(), try good.url()], size: content.count)
        #expect(try await store.bytes(0..<100, of: file) == content.prefix(100))
        #expect(good.requests.isEmpty)
        let end = Int64(Self.block + 5)..<Int64(Self.block + 10)
        #expect(try await store.bytes(end, of: file) == content.subdata(in: (Self.block + 5)..<(Self.block + 10)))
    }

    @Test func refusalByEveryAddress_isAnError_andByOneIsNot() async throws {
        let content = RangeServer.content(1000)
        let gone = try await RangeServer(content) { _ in .status(404) }
        let secret = try await RangeServer(content) { _ in .status(403) }
        let good = try await RangeServer(content)
        let store = Self.store()
        let (first, second) = (try gone.url(), try secret.url())
        await #expect(throws: RangeStoreError.refused([first: 404, second: 403])) {
            try await store.bytes(0..<10, of: Self.file([first, second]))
        }
        let third = try good.url()
        let file = Self.file([first, second, third], item: "other")
        #expect(try await store.bytes(0..<1000, of: file) == content)
        #expect(await store.counts(of: file).lastStatus == [first: 404, second: 403, third: 206])
    }

    @Test func manyReadersWithRandomTrouble_getExactlyTheirBytes() async throws {
        let content = RangeServer.content(12 * Self.block + 77)
        let script: RangeServer.Script = { request in
            switch request.number % 7 {
            case 1: .cut(request.number * 7919 % 400_000)
            case 3: .status(500)
            case 5: .cut(0)
            default: .content
            }
        }
        let servers = [try await RangeServer(content, script: script), try await RangeServer(content, script: script)]
        let folder = TestFolder()
        var configuration = Self.quick
        configuration.memoryBytes = 3 * Self.block
        configuration.delays = [0, 0.02]
        let store = Self.store(configuration, disk: DiskCache(folder: folder.url, mostBytes: 6 * Self.block))
        let file = Self.file(try servers.map { try $0.url() }, size: content.count)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<40 {
                let first = index * 104_729 % (content.count - 1), count = 1 + index * 65_537 % 1_500_000
                let range = first..<min(content.count, first + count)
                group.addTask {
                    let reader = Task { try await store.bytes(Int64(range.lowerBound)..<Int64(range.upperBound), of: file) }
                    if index % 5 == 0 {
                        try await Task.sleep(for: .milliseconds(index))
                        reader.cancel()
                        _ = try? await reader.value
                    } else {
                        let bytes = try await reader.value
                        #expect(bytes == content.subdata(in: range), "\(range)")
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await store.counts(of: file).missing == 0)
        #expect(await store.memoryBytes <= configuration.memoryBytes)
    }

    // MARK: - Another content

    @Test func changedSize_dropsWhatWasHeld_alsoOnDisk() async throws {
        let old = RangeServer.content(3 * Self.block), new = RangeServer.content(2 * Self.block + 7, seed: 9)
        let server = try await RangeServer(old)
        let folder = TestFolder()
        let disk = DiskCache(folder: folder.url)
        let store = Self.store(disk: disk)
        let file = Self.file([try server.url()], size: old.count)
        #expect(try await store.bytes(0..<10, of: file) == old.prefix(10))
        #expect(try await Self.until { await disk.bytes(of: file.key) == Self.block })

        server.content = new
        await #expect(throws: RangeStoreError.changed(size: Int64(new.count))) {
            try await store.bytes(Int64(Self.block)..<Int64(Self.block + 10), of: file)
        }
        #expect(await disk.bytes(of: file.key) == 0)
        // Who still has the old size is told again. With the new size the new content comes, also where the old was held
        await #expect(throws: RangeStoreError.changed(size: Int64(new.count))) { try await store.bytes(0..<10, of: file) }
        let current = file.resized(to: Int64(new.count))
        #expect(try await store.bytes(0..<Int64(new.count), of: current) == new)
    }

    @Test func oneServerWithAnotherSize_isLeftForTheOther() async throws {
        let content = RangeServer.content(2 * Self.block)
        let stale = try await RangeServer(RangeServer.content(Self.block, seed: 5))
        let good = try await RangeServer(content)
        let store = Self.store()
        let file = Self.file([try stale.url(), try good.url()], size: content.count)
        #expect(try await store.bytes(0..<Int64(content.count), of: file) == content)
        #expect(await store.counts(of: file).network == Int64(content.count), "No byte of the other content was taken")
    }

    // MARK: - Connections

    @Test func neverMoreThanFourConnectionsToAServer_andSixInAll() async throws {
        let content = RangeServer.content(40 * Self.block)
        let servers = [try await RangeServer(content, delay: 0.05), try await RangeServer(content, delay: 0.05)]
        let store = Self.store()
        let mirrors = try servers.map { try $0.url() }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<4 {
                let file = Self.file(mirrors, item: "\(index)", size: content.count)
                group.addTask {
                    let bytes = try await store.bytes(0..<Int64(content.count), of: file, priority: .current)
                    #expect(bytes == content)
                }
            }
            try await group.waitForAll()
        }
        #expect(servers.map(\.mostOpen).max() == 4, "All that is allowed is used, and no more")
        #expect(servers.map(\.mostOpen).reduce(0, +) <= 8)
        #expect(servers[1].requests.isEmpty == false, "The other server helps when the first is busy")
    }

    /// The stock fills all it may. The video on screen must not wait behind it.
    @Test func videoOnScreen_goesBeforeTheStock() async throws {
        let content = RangeServer.content(4 * Self.block)
        let server = try await RangeServer(content, pace: 400_000)
        let store = Self.store()
        let mirror = try server.url()
        let stock = (0..<8).map { index in
            Task { try await store.bytes(0..<Int64(content.count), of: Self.file([mirror], item: "\(index)", size: content.count)) }
        }
        defer { stock.forEach { $0.cancel() } }
        try #require(try await Self.until { server.requests.count == 3 })
        let began = ProcessInfo.processInfo.systemUptime
        _ = try await store.bytes(0..<10_000, of: Self.file([mirror], item: "current", size: content.count), priority: .current)
        #expect(ProcessInfo.processInfo.systemUptime - began < 1, "A request of the stock takes 2.6 s")
    }

    @Test func redirect_isFollowed_andRemembered() async throws {
        let content = RangeServer.content(3 * Self.block)
        let server = try await RangeServer(content)
        let target = try server.url("12/items/item/film.mp4").absoluteString
        let permanent = try await RangeServer(Data()) { _ in .status(302, ["Location": target]) }
        let store = Self.store()
        let file = Self.file([try permanent.url()], size: content.count)
        #expect(try await store.bytes(0..<10, of: file) == content.prefix(10))
        #expect(try await store.bytes(Int64(Self.block)..<Int64(content.count), of: file) == content.suffix(2 * Self.block))
        #expect(permanent.requests.count == 1)
        #expect(server.requests.count == 2)
    }

    @Test func loginCookie_goesOnlyWhereTheAppSendsIt() async throws {
        let server = try await RangeServer(RangeServer.content(100))
        let store = Self.store(cookie: "secret=1")
        _ = try await store.bytes(0..<100, of: Self.file([try server.url()]))
        _ = await store.status(of: try server.url())
        #expect(server.requests.count == 2)
        #expect(server.requests.allSatisfy { $0.headers["cookie"] == nil })
        #expect(server.requests.allSatisfy { $0.headers["accept-encoding"] == "identity" })

        let archive = try #require(URL(string: "https://dn800302.us.archive.org/1/items/a/b.mp4"))
        let request = RangeTransfer.request(archive, bytes: 5..<10, cookie: "secret=1", silence: 1)
        #expect(request.value(forHTTPHeaderField: "Cookie") == "secret=1")
        #expect(request.value(forHTTPHeaderField: "Range") == "bytes=5-9")
    }

    // MARK: - The life of the app

    @Test func leavingTheApp_endsTransfers_andTheyGoOnAfterwards() async throws {
        let content = RangeServer.content(3 * Self.block)
        let server = try await RangeServer(content, pace: 500_000)
        let store = Self.store()
        let file = Self.file([try server.url()], size: content.count)
        let reader = Task { try await store.bytes(0..<Int64(content.count), of: file) }
        try #require(try await Self.until { await store.counts(of: file).network > 300_000 })

        await store.suspend()
        #expect(try await Self.until { server.abandoned == 1 })
        try await Task.sleep(for: .milliseconds(300))
        let paused = await store.counts(of: file)
        #expect(server.requests.count == 1, "Nothing is asked for while the app is away")

        await store.resume()
        #expect(try await reader.value == content)
        #expect(server.requests.map(\.range.lowerBound) == [0, Int(paused.network)], "It goes on where it was")
        #expect(await store.counts(of: file).network == Int64(content.count))
    }

    /// A small read has one quick attempt, which nobody else watches. Without an end it held a film up for seconds after the return.
    @Test(arguments: [true, false]) func smallRead_endsWithTheConnection(leaves: Bool) async throws {
        let content = RangeServer.content(3_000_000), server = try await RangeServer(content) { $0.number == 0 ? .silence : .content }
        var configuration = Self.quick
        configuration.silence = 20
        let store = Self.store(configuration)
        await store.networkChanged(NetworkConditions())
        let file = Self.file([try server.url()], size: content.count)
        let reader = Task { try await store.exactBytes(1_000_000..<1_000_700, of: file, priority: .current) }
        try #require(try await Self.until { server.requests.count == 1 })
        let began = ProcessInfo.processInfo.systemUptime
        if leaves {
            await store.suspend()
            #expect(try await Self.until { server.abandoned == 1 })
            await store.resume()
        } else {
            await store.networkChanged(NetworkConditions(isExpensive: true))
        }
        #expect(try await reader.value == content.subdata(in: 1_000_000..<1_000_700))
        #expect(ProcessInfo.processInfo.systemUptime - began < 10)
        #expect(await store.troubled.isEmpty, "Nothing is wrong with the server")
    }

    @Test func anotherNetwork_replacesConnectionsAtOnce() async throws {
        let content = RangeServer.content(Self.block)
        var configuration = Self.quick
        configuration.silenceAlone = 30
        let server = try await RangeServer(content) { $0.number == 0 ? .stop(100_000) : .content }
        let store = Self.store(configuration)
        await store.networkChanged(NetworkConditions())
        let file = Self.file([try server.url()], size: content.count)
        let reader = Task { try await store.bytes(0..<Int64(content.count), of: file) }
        try #require(try await Self.until { await store.counts(of: file).network == 100_000 })
        let changed = ProcessInfo.processInfo.systemUptime
        await store.networkChanged(NetworkConditions(isExpensive: true))
        #expect(try await reader.value == content)
        #expect(ProcessInfo.processInfo.systemUptime - changed < 10, "It does not wait for the 30 s of silence")
        #expect(server.requests.map(\.range.lowerBound) == [0, 100_000])
    }

    @Test func cancelledReader_endsItsLoading_butNotWhatOthersNeed() async throws {
        let content = RangeServer.content(Self.block)
        let server = try await RangeServer(content, pace: 300_000)
        let store = Self.store()
        let file = Self.file([try server.url()], size: content.count)
        let alone = Task { try await store.bytes(0..<Int64(content.count), of: file) }
        try #require(try await Self.until { server.requests.count == 1 })
        let other = Task { try await store.bytes(0..<Int64(content.count), of: file) }
        try await Task.sleep(for: .milliseconds(100))
        alone.cancel()
        await #expect(throws: CancellationError.self) { try await alone.value }
        #expect(try await other.value == content)
        #expect(server.requests.count == 1)

        let second = Self.file([try server.url()], item: "second", size: content.count)
        let last = Task { try await store.bytes(0..<Int64(content.count), of: second) }
        try #require(try await Self.until { server.requests.count == 2 })
        last.cancel()
        _ = try? await last.value
        #expect(try await Self.until { server.abandoned == 1 })
    }

    // MARK: - Memory, disk, counts

    @Test func memoryStaysUnderItsLimit_andTheRestComesFromDisk() async throws {
        let content = RangeServer.content(24 * Self.block + 5)
        let server = try await RangeServer(content)
        let folder = TestFolder()
        var configuration = Self.quick
        configuration.memoryBytes = 4 * Self.block
        let store = Self.store(configuration, disk: DiskCache(folder: folder.url))
        let file = Self.file([try server.url()], size: content.count)
        let watcher = Task {
            var most = 0
            while !Task.isCancelled {
                most = max(most, await store.memoryBytes)
                try? await Task.sleep(for: .milliseconds(1))
            }
            return most
        }
        #expect(try await store.bytes(0..<Int64(content.count), of: file) == content)
        #expect(try await store.bytes(0..<Int64(content.count), of: file) == content)
        watcher.cancel()
        #expect(await watcher.value <= configuration.memoryBytes, "Blocks that are still loading count too")
        #expect(await store.memoryBytes <= configuration.memoryBytes)
        #expect(server.sentBytes == content.count, "What memory let go comes from the disk")
        await store.dropMemory()
        #expect(await store.counts(of: file).held == 0)
        #expect(await store.counts(of: file).stored == Int64(content.count))
    }

    /// A reader was once left with a film that the store no longer knew, and then neither data nor giving up reached it.
    @Test func filmThatIsClosedWhileAReaderOpensIt_canStillBeGivenUp() async throws {
        let server = try await RangeServer(RangeServer.content(1000)) { _ in .silence }
        let url = try server.url()
        for round in 0..<30 {
            let store = Self.store(), file = Self.file([url], item: "item \(round)")
            let reader = Task { try await store.bytes(0..<100, of: file) }
            for _ in 0..<round { await store.close(file) }
            try await Task.sleep(for: .milliseconds(2))
            await store.close(file)
            reader.cancel()
            let isOver = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    // Not `reader.value` alone: that would wait for as long as the reader does
                    let end = AsyncStream<Void> { continuation in
                        Task {
                            _ = await reader.result
                            continuation.finish()
                        }
                    }
                    for await _ in end {}
                    return !Task.isCancelled
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(3))
                    return false
                }
                defer { group.cancelAll() }
                return await group.next() ?? false
            }
            try #require(isOver, "Round \(round)")
        }
    }

    /// Finished blocks have to make room as soon as others grow, not when those are finished.
    @Test func blocksThatAreStillLoading_pushOthersOut() async throws {
        let server = try await RangeServer(RangeServer.content(4 * Self.block)) { $0.path.contains("slow") ? .stop(200_000) : .content }
        var configuration = Self.quick
        configuration.memoryBytes = 4 * Self.block
        let store = Self.store(configuration), full = Self.file([try server.url()]), slow = Self.file([try server.url("slow")], item: "slow")
        _ = try await store.bytes(0..<Int64(4 * Self.block), of: full)
        #expect(await store.memoryBytes == 4 * Self.block)

        let reader = Task { try await store.bytes(0..<Int64(Self.block), of: slow) }

        #expect(try await Self.until { await store.counts(of: slow).held == 200_000 })
        #expect(await store.memoryBytes == 3 * Self.block + 200_000)
        reader.cancel()
    }

    @Test func nextLaunch_findsTheFilmOnDisk() async throws {
        let content = RangeServer.content(2 * Self.block + 5)
        let server = try await RangeServer(content)
        let folder = TestFolder()
        let first = Self.store(disk: DiskCache(folder: folder.url))
        let file = Self.file([try server.url()], size: content.count)
        _ = try await first.bytes(0..<Int64(content.count), of: file)
        #expect(try await Self.until { await first.counts(of: file).stored == Int64(content.count) })

        // The item may be on another server by now
        let moved = Self.file([try #require(URL(string: "http://127.0.0.1:1/film.mp4"))])
        let second = Self.store(disk: DiskCache(folder: folder.url))
        #expect(try await second.size(of: moved) == Int64(content.count))
        #expect(try await second.bytes(0..<Int64(content.count), of: moved) == content)
        #expect(await second.counts(of: moved).network == 0)
    }

    @Test func missingBytes_areWhatReadersWaitFor() async throws {
        let content = RangeServer.content(2 * Self.block)
        let server = try await RangeServer(content) { _ in .stop(100_000) }
        var configuration = Self.quick
        configuration.silenceAlone = 30
        let store = Self.store(configuration)
        let file = Self.file([try server.url()], size: content.count)
        let reader = Task { try await store.bytes(0..<Int64(content.count), of: file) }
        defer { reader.cancel() }
        try #require(try await Self.until { await store.counts(of: file).network == 100_000 })
        let counts = await store.counts(of: file)
        #expect(counts.missing == Int64(content.count - 100_000))
        #expect(counts.held == 100_000)
        #expect(counts.lastByteAt != nil)
    }

    // MARK: - Status

    @Test func status_isWhatTheServerSays_andNilWithoutAnAnswer() async throws {
        let content = RangeServer.content(1000)
        let server = try await RangeServer(content) { request in
            switch request.path {
            case "/404": .status(404)
            case "/moved": .status(302, ["Location": "/404"])
            case "/silent": .silence
            default: .content
            }
        }
        let store = Self.store()
        #expect(try await store.status(of: server.url("ok")) == 206)
        #expect(try await store.status(of: server.url("404")) == 404)
        #expect(try await store.status(of: server.url("moved")) == 404)
        #expect(try await store.status(of: server.url("silent"), within: 1) == nil)
        #expect(server.requests.allSatisfy { $0.range == 0..<1 })
    }

    @Test func itemOfAnAddress() throws {
        #expect(RangeStore.item(of: try #require(URL(string: "https://archive.org/download/My%20Item/a/b.mp4"))) == "My Item")
        #expect(RangeStore.item(of: try #require(URL(string: "https://dn8.us.archive.org/12/items/film/a.mp4"))) == "film")
    }

    /// The Archive refuses everything, then recovers. Nothing may look like proof meanwhile.
    @Test func everythingRefused_countsAsBlocked_andEndsWithIt() async throws {
        let content = RangeServer.content(1000)
        let server = try await RangeServer(content) { $0.number < 5 ? .status(403) : .content }
        let throttle = ArchiveThrottle()
        let store = Self.store(throttle: throttle)
        for index in 0..<5 {
            #expect(await throttle.isBlocked == (index > 3))
            let mirror = try server.url("download/film\(index)/a.mp4")
            await #expect(throws: RangeStoreError.refused([mirror: 403])) {
                try await store.bytes(0..<10, of: Self.file([mirror], item: "film\(index)"))
            }
        }
        #expect(await throttle.state == .blocked)
        let mirror = try server.url("download/film0/a.mp4")
        #expect(try await store.bytes(0..<1000, of: Self.file([mirror], item: "film0")) == content, "Asking again works as before")
    }
}
}
