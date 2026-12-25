import Testing
import Foundation
@testable import LATV

/// Issue #15. Serialized because the tests look at the files the download leaves behind.
@MainActor
@Suite(.serialized)
struct TrimDownloadTests {
    private static let video = Data(repeating: 7, count: 1_000_000)
    
    private var downloadedFiles: [String] {
        let files = try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
        // The second one is what the system calls a download that is not finished
        return (files ?? []).filter { $0.hasPrefix("trim_") || $0.hasPrefix("CFNetworkDownload_") }.sorted()
    }
    
    @Test
    func download_deliversTheFile() async throws {
        // Arrange
        let server = try await LocalServer { _ in LocalServer.Response(body: Self.video) }
        let viewModel = TrimDownloadViewModel()
        var delivered: URL?
        
        // Act
        viewModel.start(identifier: "id", videoURL: server.url.appendingPathComponent("a.mp4")) { delivered = $0 }
        #expect(await eventually { delivered != nil })
        
        // Assert
        let file = try #require(delivered)
        #expect(try Data(contentsOf: file) == Self.video)
        #expect(file.pathExtension == "mp4")
        #expect(viewModel.errorMessage == nil)
        try FileManager.default.removeItem(at: file)
    }
    
    @Test
    func failedDownload_showsAnError() async throws {
        let server = try await LocalServer { _ in LocalServer.Response(status: 404) }
        let viewModel = TrimDownloadViewModel()
        
        viewModel.start(identifier: "id", videoURL: server.url.appendingPathComponent("a.mp4")) { _ in
            Issue.record("There is nothing to trim")
        }
        
        #expect(await eventually { viewModel.errorMessage != nil })
        #expect(viewModel.errorMessage?.contains("404") == true)
    }
    
    @Test
    func cancel_stopsTheTransfer() async throws {
        // Arrange - the server stalls halfway, so only the app can end the transfer
        let server = try await LocalServer { _ in LocalServer.Response(body: Self.video, stopAfter: 600_000) }
        let before = downloadedFiles
        let viewModel = TrimDownloadViewModel()
        viewModel.start(identifier: "id", videoURL: server.url.appendingPathComponent("a.mp4")) { _ in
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
        #expect(await eventually(timeout: .seconds(3)) { downloadedFiles == before })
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
        viewModel.start(identifier: "id", videoURL: server.url.appendingPathComponent("a.mp4")) { _ in
            Issue.record("Cancelled, so the trim screen must not open")
        }
        try await Task.sleep(for: .milliseconds(200))
        
        // Act
        viewModel.cancel()
        await gate.open()
        try await Task.sleep(for: .milliseconds(500))
        
        // Assert
        #expect(downloadedFiles == before)
        #expect(viewModel.errorMessage == nil)
    }
    
    @Test
    func cancel_rightAfterStarting_leavesNothingBehind() async throws {
        let server = try await LocalServer { _ in LocalServer.Response(body: Self.video) }
        let before = downloadedFiles
        
        for _ in 0..<20 {
            let viewModel = TrimDownloadViewModel()
            viewModel.start(identifier: "id", videoURL: server.url.appendingPathComponent("a.mp4")) { _ in
                Issue.record("Cancelled, so the trim screen must not open")
            }
            await Task.yield()
            viewModel.cancel()
        }
        try await Task.sleep(for: .milliseconds(300))
        
        #expect(await eventually(timeout: .seconds(3)) { downloadedFiles == before })
    }
}
