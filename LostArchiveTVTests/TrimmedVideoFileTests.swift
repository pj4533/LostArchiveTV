import Testing
import AVFoundation
@testable import LATV

/// Issue #141: exported clips used to stay in the documents directory forever.
struct TrimmedVideoFileTests {
    private struct SaveError: Error {}
    
    private func export(use: (URL) async throws -> Void) async throws {
        try await VideoTrimManager().withTrimmedVideo(
            from: TestMedia.video(),
            startTime: CMTime(seconds: 5, preferredTimescale: 600),
            endTime: CMTime(seconds: 8, preferredTimescale: 600),
            use: use
        )
    }
    
    @Test
    func exportedClip_isDeletedAfterSaving() async throws {
        var clip: URL?
        var duration = 0.0
        
        try await export { url in
            clip = url
            duration = try await AVURLAsset(url: url).load(.duration).seconds
        }
        
        let url = try #require(clip)
        #expect(abs(duration - 3) < 0.5)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
    
    @Test
    func exportedClip_isDeletedWhenSavingFails() async throws {
        var clip: URL?
        
        await #expect(throws: SaveError.self) {
            try await export { url in
                clip = url
                throw SaveError()
            }
        }
        
        let url = try #require(clip)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
    
    @Test
    func removeLeftovers_deletesOnlyExportedClips() throws {
        // Arrange
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("LATVTests-\(UUID().uuidString)")
        try files.createDirectory(at: directory.appendingPathComponent("trimmed_folder.mp4"), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let kept = ["my_trimmed_1.mp4", "trim_1.mp4", "trimmed_notes.txt", "trimmed_1.mp4.part", "video.mp4"]
        for name in kept + ["trim_\(UUID().uuidString).mp4", "trimmed_20250627_183000.mp4", "trimmed_20250627_183001.mp4"] {
            #expect(files.createFile(atPath: directory.appendingPathComponent(name).path, contents: Data([1])))
        }
        
        // Act
        TrimmedVideoFile.removeLeftovers(in: [directory])
        
        // Assert
        #expect(try files.contentsOfDirectory(atPath: directory.path).sorted() == (kept + ["trimmed_folder.mp4"]).sorted())
    }
}
