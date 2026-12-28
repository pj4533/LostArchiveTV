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
        let watching = QueueFeedViewModel.TrimStart(time: CMTime(seconds: 6.3, preferredTimescale: 600), duration: CMTime(seconds: 20, preferredTimescale: 600))

        // Act
        let (download, written) = try await start(FilmClip(film: session, place: 6.3, hold: holds.take))
        let file = try #require(written, "\(download.errorMessage ?? "")"), start = watching.inside(file)
        var exported: SeenFile?
        let trim = VideoTrimViewModel(assetURL: file.url, currentPlaybackTime: start.time, duration: start.duration) { url, start, end in
            try await VideoTrimManager().withTrimmedVideo(from: url, startTime: start, endTime: end) { exported = try await SeenFile($0) }
        }
        await trim.prepareForTrimming()
        #expect(trim.failure == nil)
        #expect(await eventually { trim.pictures?.hasWholeVideo == true && trim.pictures?.failed.isEmpty == true })
        await trim.saveTrimmedVideo()
        trim.prepareForDismissal()

        // Assert
        #expect(trim.isSaved, "\(trim.failure?.message ?? "")")
        let saved = try #require(exported), first = try #require(saved.pictures.first)
        #expect(first.time == 0 && original.nearest(to: first.look) == 63)
        #expect(abs(saved.seconds - 13.7) < 0.1 && saved.peak > 0.05)
        #expect(holds.begun == 1 && holds.open == 0)
        #expect(!FileManager.default.fileExists(atPath: file.url.path))
        withExtendedLifetime(web) {}
    }

    /// MP3 in MP4: a part of the file itself would be silent, and what is saved to Photos must not be.
    @Test func soundThatThePlayerLeavesOut_isInTheClip() async throws {
        let (session, web) = try await IndexedSession.serving("mp3-in-mp4.mp4")
        let (download, written) = try await start(FilmClip(film: session, place: 2, hold: Holds().take))
        let file = try #require(written, "\(download.errorMessage ?? "")")
        defer { try? FileManager.default.removeItem(at: file.url) }
        var exported: SeenFile?
        try await VideoTrimManager().withTrimmedVideo(from: file.url, startTime: CMTime(seconds: 1, preferredTimescale: 600),
                                                      endTime: CMTime(seconds: 3, preferredTimescale: 600)) { exported = try await SeenFile($0) }
        let saved = try #require(exported), original = try await SeenFile(try QueueTestClips.file("mp3-in-mp4", type: "mp4"))
        #expect(saved.peak > 0.05 && abs(saved.soundSeconds - 2) < 0.1 && !saved.pictures.isEmpty, "\(saved.peak) \(saved.soundSeconds)")
        #expect(original.peak == 0, "The file itself can be heard, so nothing was tested")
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

    /// The queue has dropped the video, and the user has left the app. The clip is on its way all the same.
    @Test func exportGoesOn_afterTheAppLeft_andWithoutTheQueue() async throws {
        // Arrange: about three seconds for the whole film
        let size = try Data(contentsOf: QueueTestClips.file("hevc-hev1", type: "mp4")).count
        let scene = try await FilmScene("hevc-hev1.mp4", pace: size / 12)
        let session = try scene.session()
        session.retain()
        var clip: FilmClip? = session.clip(at: 6.3, films: scene.films)
        let download = TrimDownloadViewModel()
        var file: ClipFile?

        // Act
        download.start(identifier: "id", source: clip.map(ClipSource.film)) { file = $0 }
        #expect(await eventually { !scene.web.requests.isEmpty })
        session.release()
        scene.films.suspend()
        try await Task.sleep(for: .milliseconds(300))
        #expect(file == nil, "It was too quick to show anything")

        // Assert
        #expect(await eventually(timeout: .seconds(30)) { file != nil || download.errorMessage != nil })
        let written = try #require(file, "\(download.errorMessage ?? "")")
        #expect(try await SeenFile(written.url).pictures.count > 100)
        #expect(!session.isEnded, "Trying again must be possible as long as the screen is open")
        await FilmScene.eventually("nobody loads in the background any more") { await scene.store.isSuspended }
        clip = nil
        try FileManager.default.removeItem(at: written.url)
    }

    @Test func clipThatIsLetGo_endsTheFilm() async throws {
        let scene = try await FilmScene("hevc-hev1.mp4"), session = try scene.session()
        var clip: FilmClip? = session.clip(at: 0, films: scene.films)
        #expect(session.owners == 1 && clip != nil)
        clip = nil
        #expect(await eventually { session.isEnded && scene.films.count == 0 })
    }
}
