import Testing
import Foundation
@testable import LATV

/// Issue #15. Serialized because the tests look at the files the download leaves behind.
@MainActor
@Suite(.serialized)
struct TrimDownloadTests {
    private static let video = Data(repeating: 7, count: 1_000_000)
    
    /// What the downloads of these tests have written, finished or not. Other suites write clips to the same folder at the same time.
    /// Those are told apart by their first byte. One that is still empty counts until it has one.
    private var downloadedFiles: Set<String> {
        let folder = FileManager.default.temporaryDirectory
        let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        return Set((files ?? []).filter { name in
            // What the system calls a download that is not finished
            if name.hasPrefix("CFNetworkDownload_") { return true }
            guard name.hasPrefix("trim_"), let file = try? FileHandle(forReadingFrom: folder.appendingPathComponent(name)) else { return false }
            defer { try? file.close() }
            let first = try? file.read(upToCount: 1)
            return first?.first.map { $0 == Self.video.first } ?? true
        })
    }
    
    private func nothingIsLeft(besides before: Set<String>) async -> Bool {
        await eventually(timeout: .seconds(3)) { downloadedFiles.isSubset(of: before) }
    }
    
    @Test
    func download_deliversTheFile() async throws {
        // Arrange
        let server = try await LocalServer { _ in LocalServer.Response(body: Self.video) }
        let viewModel = TrimDownloadViewModel()
        var delivered: URL?
        
        // Act
        viewModel.start(identifier: "id", source: .file(server.url.appendingPathComponent("a.mp4"))) { delivered = $0.url }
        #expect(await eventually { delivered != nil })
        
        // Assert
        let file = try #require(delivered)
        #expect(try Data(contentsOf: file) == Self.video)
        #expect(file.pathExtension == "mp4")
        #expect(viewModel.errorMessage == nil)
        try FileManager.default.removeItem(at: file)
    }
    
    /// The trim screen could not be opened with `-FixedFeed`: the download still went to archive.org.
    @Test
    func download_comesFromTheServerOfTheFixedFeed() async throws {
        // Arrange
        let server = try await LocalServer { request in
            request.target == "/archive.org/download/a/b.mp4" ? .init(body: Self.video) : .init(status: 404)
        }
        let feed = FixedFeed(server: server.url)
        let viewModel = TrimDownloadViewModel()
        var delivered: URL?
        
        // Act
        let source = try #require(ArchiveAddress.download(identifier: "a", file: "b.mp4"))
        FixedFeed.$active.withValue(feed) {
            viewModel.start(identifier: "a", source: .file(source)) { delivered = $0.url }
        }
        
        // Assert
        #expect(await eventually { delivered != nil || viewModel.errorMessage != nil })
        #expect(try Data(contentsOf: try #require(delivered)) == Self.video)
        if let delivered { try FileManager.default.removeItem(at: delivered) }
    }
    
    @Test
    func failedDownload_showsAnError() async throws {
        let server = try await LocalServer { _ in LocalServer.Response(status: 404) }
        let viewModel = TrimDownloadViewModel()
        
        viewModel.start(identifier: "id", source: .file(server.url.appendingPathComponent("a.mp4"))) { _ in
            Issue.record("There is nothing to trim")
        }
        
        #expect(await eventually { viewModel.errorMessage != nil })
        #expect(viewModel.errorMessage?.contains("404") == true)
    }
    
    @Test
    func failedDownload_canBeTriedAgain() async throws {
        // Arrange
        let requests = Requests()
        let server = try await LocalServer { _ in
            await requests.next() == 1 ? LocalServer.Response(status: 503) : LocalServer.Response(body: Self.video)
        }
        let viewModel = TrimDownloadViewModel()
        var delivered: [URL] = []
        viewModel.start(identifier: "id", source: .file(server.url.appendingPathComponent("a.mp4"))) { delivered.append($0.url) }
        #expect(await eventually { viewModel.errorMessage != nil })
        
        // Act
        viewModel.retry()
        viewModel.retry()
        
        // Assert
        #expect(viewModel.errorMessage == nil)
        #expect(await eventually { !delivered.isEmpty })
        #expect(delivered.count == 1)
        for file in delivered { try FileManager.default.removeItem(at: file) }
    }
    
    /// The app cancels the shared session when it goes to the background, for example to answer a message.
    @Test
    func download_survivesTheAppGoingToTheBackground() async throws {
        let gate = ResponseGate()
        let server = try await LocalServer { _ in
            await gate.wait()
            return LocalServer.Response(body: Self.video)
        }
        let viewModel = TrimDownloadViewModel()
        var delivered: URL?
        viewModel.start(identifier: "id", source: .file(server.url.appendingPathComponent("a.mp4"))) { delivered = $0.url }
        try await Task.sleep(for: .milliseconds(200))
        
        for task in await URLSession.shared.allTasks where task.originalRequest?.url?.host() == server.url.host()
            && task.originalRequest?.url?.port == server.url.port { task.cancel() }
        await gate.open()
        
        #expect(await eventually { delivered != nil })
        #expect(viewModel.errorMessage == nil)
        if let delivered { try FileManager.default.removeItem(at: delivered) }
    }
    
    @Test
    func cancel_stopsTheTransfer() async throws {
        // Arrange - the server stalls halfway, so only the app can end the transfer
        let server = try await LocalServer { _ in LocalServer.Response(body: Self.video, stopAfter: 600_000) }
        let before = downloadedFiles
        let viewModel = TrimDownloadViewModel()
        viewModel.start(identifier: "id", source: .file(server.url.appendingPathComponent("a.mp4"))) { _ in
            Issue.record("Cancelled, so the trim screen must not open")
        }
        #expect(await eventually { viewModel.progress > 0 })
        
        // Act
        viewModel.cancel()
        
        // Assert
        var abandoned = 0
        for _ in 0..<150 where abandoned == 0 {
            try await Task.sleep(for: .milliseconds(20))
            abandoned = await server.abandonedDownloads
        }
        #expect(abandoned == 1)
        #expect(await nothingIsLeft(besides: before))
        #expect(viewModel.errorMessage == nil)
    }
    
    /// The trim screen used to open by itself when the download finished later.
    @Test
    func cancel_justBeforeTheEnd_doesNotOpenTheTrimScreen() async throws {
        // Arrange
        let gate = ResponseGate()
        let server = try await LocalServer { _ in
            await gate.wait()
            return LocalServer.Response(body: Self.video)
        }
        let before = downloadedFiles
        let viewModel = TrimDownloadViewModel()
        viewModel.start(identifier: "id", source: .file(server.url.appendingPathComponent("a.mp4"))) { _ in
            Issue.record("Cancelled, so the trim screen must not open")
        }
        try await Task.sleep(for: .milliseconds(200))
        
        // Act
        viewModel.cancel()
        await gate.open()
        try await Task.sleep(for: .milliseconds(500))
        
        // Assert
        #expect(await nothingIsLeft(besides: before))
        #expect(viewModel.errorMessage == nil)
    }
    
    @Test
    func cancel_rightAfterStarting_leavesNothingBehind() async throws {
        let server = try await LocalServer { _ in LocalServer.Response(body: Self.video) }
        let before = downloadedFiles
        
        for _ in 0..<20 {
            let viewModel = TrimDownloadViewModel()
            viewModel.start(identifier: "id", source: .file(server.url.appendingPathComponent("a.mp4"))) { _ in
                Issue.record("Cancelled, so the trim screen must not open")
            }
            await Task.yield()
            viewModel.cancel()
        }
        try await Task.sleep(for: .milliseconds(300))
        
        #expect(await nothingIsLeft(besides: before))
    }
}

private actor Requests {
    private var count = 0
    func next() -> Int { count += 1; return count }
}
