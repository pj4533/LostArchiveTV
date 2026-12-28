import Foundation
import Network
import os
import Testing
@testable import LATV

extension QueueSuites {
/// The app's own web server, asked as AVPlayer asks it. What a player makes of it is in `FragmentPlaybackTests`.
/// By itself: a port that is closed for a moment is free for the servers of all other tests.
@Suite(.timeLimit(.minutes(1)))
struct MediaServerTests {
    /// Gives each name its answer, and counts how often one was asked for.
    private actor Film: ServedMedia {
        private let answers: [String: @Sendable () -> MediaAnswer]
        private(set) var asked: [String] = []

        init(_ answers: [String: @Sendable () -> MediaAnswer]) { self.answers = answers }

        func answer(for name: String) -> MediaAnswer? {
            asked.append(name)
            return answers[name]?()
        }
    }

    private static let content = RangeServer.content(700_000)

    private static func film() -> Film {
        Film(["film.m3u8": { .playlist("#EXTM3U\n") }, "1.m4s": { MediaAnswer(content, type: MediaAnswer.fragmentType) }])
    }

    /// A client without a memory of earlier answers
    private static func client() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        return URLSession(configuration: configuration)
    }

    private static func get(_ url: URL, _ session: URLSession = client(), range: String? = nil,
                            method: String = "GET") async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(range.map { "bytes=\($0)" }, forHTTPHeaderField: "Range")
        let (data, response) = try await session.data(for: request)
        return (data, try #require(response as? HTTPURLResponse))
    }

    // MARK: - Answers

    @Test func files_arriveWhole_withTypeAndLength() async throws {
        let server = MediaServer()
        let film = await server.add(Self.film())
        let session = Self.client()

        let (list, listAnswer) = try await Self.get(try await server.address(of: "film.m3u8", in: film), session)
        let (piece, answer) = try await Self.get(try await server.address(of: "1.m4s", in: film), session)

        #expect(String(decoding: list, as: UTF8.self) == "#EXTM3U\n")
        #expect(listAnswer.mimeType == "application/vnd.apple.mpegurl")
        #expect(piece == Self.content)
        #expect(answer.mimeType == "video/mp4")
        #expect(answer.expectedContentLength == Int64(Self.content.count))
    }

    @Test(arguments: [("0-0", 0..<1), ("10-19", 10..<20), ("300000-", 300_000..<700_000), ("-500", 699_500..<700_000),
                      ("699999-900000", 699_999..<700_000)])
    func ranges_areExact(_ asked: String, _ part: Range<Int>) async throws {
        let server = MediaServer()
        let film = await server.add(Self.film())
        let (data, answer) = try await Self.get(try await server.address(of: "1.m4s", in: film), range: asked)

        #expect(answer.statusCode == 206)
        #expect(data == Self.content.subdata(in: part))
        #expect(answer.value(forHTTPHeaderField: "Content-Range") == "bytes \(part.lowerBound)-\(part.upperBound - 1)/700000")
    }

    @Test func rangeBehindTheEnd_isRefused_andHeadHasNoBody() async throws {
        let server = MediaServer()
        let film = await server.add(Self.film())
        let url = try await server.address(of: "1.m4s", in: film)
        let session = Self.client()

        #expect(try await Self.get(url, session, range: "700000-").1.statusCode == 416)
        let (data, answer) = try await Self.get(url, session, method: "HEAD")
        #expect(data.isEmpty)
        #expect(answer.expectedContentLength == 700_000)
        // The connection is still good for the next one
        #expect(try await Self.get(url, session).0 == Self.content)
    }

    @Test func lengthThatIsNotKnown_isNoObstacle() async throws {
        let parts = [Self.content.prefix(100), Data(), Self.content.dropFirst(100)]
        let server = MediaServer()
        let film = await server.add(Film(["1.m4s": {
            let left = Parts(parts)
            return MediaAnswer(type: MediaAnswer.fragmentType, length: nil) { await left.next() }
        }]))
        let (data, answer) = try await Self.get(try await server.address(of: "1.m4s", in: film))

        #expect(data == Self.content)
        #expect(answer.expectedContentLength == -1)
    }

    private actor Parts {
        private var parts: [Data]
        init(_ parts: [Data]) { self.parts = parts }
        func next() -> Data? { parts.isEmpty ? nil : parts.removeFirst() }
    }

    /// Reads from the connection itself, because `URLSession` keeps headers back until there are bytes.
    @Test func headers_arriveLongBeforeTheBytes() async throws {
        let gate = ResponseGate()
        let server = MediaServer()
        let film = await server.add(Film(["1.m4s": {
            .later(type: MediaAnswer.fragmentType, length: 5) { await gate.wait(); return Data("bytes".utf8) }
        }]))
        let url = try await server.address(of: "1.m4s", in: film)
        let connection = try Self.connect(to: url)
        defer { connection.cancel() }

        await Self.send("GET \(url.path) HTTP/1.1\r\n\r\n", on: connection)
        let head = await Self.receive(connection)
        #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(head.contains("Content-Length: 5\r\n"))
        #expect(head.hasSuffix("\r\n\r\n"))
        await gate.open()
        #expect(await Self.receive(connection) == "bytes")
    }

    private static func connect(to url: URL) throws -> NWConnection {
        let port = try #require(url.port.flatMap { NWEndpoint.Port(rawValue: UInt16($0)) })
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        connection.start(queue: .global())
        return connection
    }

    private static func send(_ text: String, on connection: NWConnection) async {
        await withCheckedContinuation { continuation in
            connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in continuation.resume() })
        }
    }

    private static func receive(_ connection: NWConnection) async -> String {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 10_000) { data, _, _, _ in
                continuation.resume(returning: String(decoding: data ?? Data(), as: UTF8.self))
            }
        }
    }

    @Test func pieceThatCannotBeFinished_isABrokenConnection_notAShortFile() async throws {
        let server = MediaServer()
        let film = await server.add(Film([
            "throws.m4s": {
                let left = Parts([Self.content.prefix(1000)])
                return MediaAnswer(type: MediaAnswer.fragmentType, length: 700_000) {
                    guard let data = await left.next() else { throw URLError(.cannotDecodeRawData) }
                    return data
                }
            },
            "short.m4s": {
                let left = Parts([Self.content.prefix(1000)])
                return MediaAnswer(type: MediaAnswer.fragmentType, length: 700_000) { await left.next() }
            },
        ]))
        for name in ["throws.m4s", "short.m4s"] {
            let url = try await server.address(of: name, in: film)
            let error = await #expect(throws: URLError.self) { try await Self.get(url) }
            #expect(error?.code == .networkConnectionLost, "\(name)")
        }
    }

    // MARK: - Who may ask

    @Test func strangers_getNothing() async throws {
        let server = MediaServer()
        let content = Self.film(), film = await server.add(content), other = await server.add(Self.film())
        let url = try await server.address(of: "1.m4s", in: film)
        let secret = url.pathComponents[1]
        let port = try #require(url.port)

        #expect(secret.count >= 32)
        for path in ["1.m4s", "wrong/1.m4s", "/1.m4s", "\(secret.lowercased())/1.m4s", "\(secret.dropLast())/1.m4s", "\(secret)"] {
            let guess = try #require(URL(string: "http://127.0.0.1:\(port)/\(path)"))
            #expect(try await Self.get(guess).1.statusCode == 404, "\(path)")
        }
        #expect(await content.asked.isEmpty)
        #expect(try await Self.get(url.deletingLastPathComponent().appending(path: "2.m4s")).1.statusCode == 404)

        // After its film is gone, a port is closed. The others stay.
        let otherURL = try await server.address(of: "1.m4s", in: other)
        await server.remove(film)
        await #expect(throws: URLError.self) { try await Self.get(url) }
        #expect(try await Self.get(otherURL).1.statusCode == 200)
        await #expect(throws: MediaServer.Failure.unknownFilm) { try await server.address(of: "1.m4s", in: film) }
    }

    @Test func clientThatLeaves_endsTheWorkForIt() async throws {
        let isEnded = OSAllocatedUnfairLock(initialState: false), began = ResponseGate()
        let server = MediaServer()
        let film = await server.add(Film(["1.m4s": {
            .later(type: MediaAnswer.fragmentType, length: 10) {
                await began.open()
                do { try await Task.sleep(for: .seconds(50)) } catch { isEnded.withLock { $0 = true } }
                return Data(count: 10)
            }
        }]))
        let url = try await server.address(of: "1.m4s", in: film)
        let asking = Task { try await Self.get(url, Self.client()) }
        await began.wait()
        asking.cancel()
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !isEnded.withLock({ $0 }), ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(isEnded.withLock { $0 })
    }

    @Test func nonsense_doesNotDisturbTheServer() async throws {
        let server = MediaServer()
        let film = await server.add(Self.film())
        let url = try await server.address(of: "1.m4s", in: film)
        for text in ["\r\n\r\n", "GET\r\n\r\n", "POST /x HTTP/1.1\r\n\r\n", String(repeating: "x", count: 100_000)] {
            let connection = try Self.connect(to: url)
            await Self.send(text, on: connection)
            connection.cancel()
        }
        #expect(try await Self.get(url).0 == Self.content)
    }

    // MARK: - The life of the app

    @Test func suspend_closesThePorts_andResumeOpensTheSameOnes() async throws {
        let server = MediaServer()
        let one = await server.add(Self.film()), other = await server.add(Self.film()), unused = await server.add(Self.film())
        let session = Self.client()
        let urls = [try await server.address(of: "1.m4s", in: one), try await server.address(of: "1.m4s", in: other)]
        #expect(urls[0].port != urls[1].port)
        for url in urls { _ = try await Self.get(url, session) }

        for _ in 0..<3 {
            await server.suspend()
            for url in urls { await #expect(throws: URLError.self) { try await Self.get(url, session) } }
            await #expect(throws: MediaServer.Failure.suspended) { try await server.address(of: "1.m4s", in: unused) }
            #expect(await server.resume().isEmpty)
            for url in urls { #expect(try await Self.get(url, session).0 == Self.content) }
        }
    }

    /// A visit to the home screen can be shorter than the system needs to free a port.
    @Test func quickReturns_keepThePort() async throws {
        let server = MediaServer(), film = await server.add(Self.film())
        let url = try await server.address(of: "1.m4s", in: film)
        for round in 0..<60 {
            await server.suspend()
            #expect(await server.resume().isEmpty, "round \(round)")
        }
        #expect(try await Self.get(url).0 == Self.content)
    }

    @Test func portTakenByAnotherApp_isReported() async throws {
        let server = MediaServer()
        let one = await server.add(Self.film()), other = await server.add(Self.film())
        let url = try await server.address(of: "1.m4s", in: one)
        _ = try await server.address(of: "1.m4s", in: other)
        await server.suspend()

        // The system needs a moment to free the port
        var thief: Int32?
        while thief == nil {
            thief = try Self.occupy(try #require(url.port))
            try await Task.sleep(for: .milliseconds(20))
        }
        defer { thief.map { _ = close($0) } }
        #expect(await server.resume() == [one])
        let now = try await server.address(of: "1.m4s", in: one)
        #expect(now.port != url.port)
        #expect(try await Self.get(now).0 == Self.content)
    }

    /// Listens on a port without letting anybody share it. Nil while it is in use.
    private static func occupy(_ port: Int) throws -> Int32? {
        let handle = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var yes: Int32 = 1
        setsockopt(handle, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(handle, 1) == 0 else {
            close(handle)
            return nil
        }
        return handle
    }
}
}
