//
//  StoredTrimTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

/// Trimming a film that only plays in pieces, with the parts of the trim screen itself.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3)))
struct StoredTrimTests {
    /// Whether a film may be closed and its store put to rest.
    @MainActor private final class Holds {
        var begun = 0, open = 0
        nonisolated init() {}
        nonisolated var take: @MainActor @Sendable () -> @MainActor @Sendable () -> Void {
            { self.begun += 1; self.open += 1; return { self.open -= 1 } }
        }
    }

    private func start(_ clip: FilmClip) async throws -> (TrimDownloadViewModel, ClipFile?) {
        let download = TrimDownloadViewModel()
        var file: ClipFile?
        download.start(identifier: "id", source: .film(clip)) { file = $0 }
        #expect(await eventually(timeout: .seconds(30)) { file != nil || download.errorMessage != nil })
        return (download, file)
    }

    /// The film cannot be opened from its own file. The clip begins with the very picture that was on screen.
    @Test func relabelledFilm_opensInTheTrimModel_andExports() async throws {
        // Arrange
        let original = try await SeenFile(try QueueTestClips.file("ordinary", type: "mp4")), holds = Holds()
        let (session, web) = try await IndexedSession.serving("hevc-hev1.mp4")
        let watching = QueueFeedViewModel.TrimStart(time: CMTime(seconds: 13.3, preferredTimescale: 600), duration: CMTime(seconds: 20, preferredTimescale: 600))

        // Act
        let (download, written) = try await start(FilmClip(film: session, place: 13.3, hold: holds.take))
        let file = try #require(written, "\(download.errorMessage ?? "")"), start = watching.inside(file)
        var exported: SeenFile?
        let trim = VideoTrimViewModel(assetURL: file.url, currentPlaybackTime: start.time, duration: start.duration) { url, start, end in
            try await VideoTrimManager().withTrimmedVideo(from: url, startTime: start, endTime: end) { exported = try await SeenFile($0) }
        }
        await trim.prepareForTrimming()
        #expect(trim.failure == nil)
        #expect(await eventually { !trim.thumbnails.isEmpty && trim.thumbnails.allSatisfy { $0 != nil } })
        await trim.saveTrimmedVideo()
        trim.prepareForDismissal()

        // Assert
        #expect(trim.isSaved, "\(trim.failure?.message ?? "")")
        let saved = try #require(exported), first = try #require(saved.pictures.first)
        #expect(first.time == 0 && original.nearest(to: first.look) == 133)
        #expect(abs(saved.seconds - 6.7) < 0.1 && saved.peak > 0.05)
        #expect(holds.begun == 1 && holds.open == 0)
        #expect(!FileManager.default.fileExists(atPath: file.url.path))
        withExtendedLifetime(web) {}
    }

    @Test func placeInTheFilm_becomesThePlaceInTheFile() {
        let start = QueueFeedViewModel.TrimStart(time: CMTime(seconds: 4000, preferredTimescale: 600), duration: CMTime(seconds: 6000, preferredTimescale: 600))
        let file = URL(fileURLWithPath: "/none.mp4")
        let inside = start.inside(ClipFile(url: file, seconds: 3700.5..<4300))
        #expect(inside.time.seconds == 299.5 && inside.duration.seconds == 599.5)
        #expect(start.inside(ClipFile(url: file, seconds: nil)) == start)
        #expect(start.inside(ClipFile(url: file, seconds: 0..<3000)).time.seconds == 3000)
    }

    /// The film stays open as long as it is read, and no longer. Nothing about formats or servers is shown.
    @Test func filmThatIsGone_isExplainedPlainly_andLetGo() async throws {
        let holds = Holds(), (session, web) = try await IndexedSession.serving("hevc-hev1.mp4") { _ in .status(404) }
        let (download, file) = try await start(FilmClip(film: session, place: 1, hold: holds.take))
        #expect(file == nil && download.errorMessage == "The video could not be loaded")
        #expect(holds.begun == 1 && holds.open == 0)
        withExtendedLifetime(web) {}
    }

    @Test func cancelling_letsTheFilmGo() async throws {
        let holds = Holds(), (session, web) = try await IndexedSession.serving("hevc-hev1.mp4") { _ in .silence }
        let download = TrimDownloadViewModel()
        download.start(identifier: "id", source: .film(FilmClip(film: session, place: 1, hold: holds.take))) { _ in Issue.record("Cancelled") }
        #expect(await eventually { holds.open == 1 })
        download.cancel()
        #expect(await eventually { holds.open == 0 })
        #expect(download.errorMessage == nil)
        withExtendedLifetime(web) {}
    }
}
