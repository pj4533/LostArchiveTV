//
//  VideoTrimViewModelTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Combine
import Testing
@testable import LATV

@MainActor
@Suite(.serialized)
struct VideoTrimViewModelTests {
    private struct SaveError: LocalizedError {
        var errorDescription: String? { "The disk is full." }
    }
    
    /// A copy, because the trim screen deletes its file.
    private func download() async throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("trim-test-\(UUID().uuidString).mp4")
        try FileManager.default.copyItem(at: try await TestMedia.video(), to: file)
        return file
    }
    
    private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
    
    // MARK: - #160
    
    @Test(arguments: [
        (0.0, 600.0, 0.0, 60.0), (100, 600, 100, 160), (570, 600, 570, 600), // As much as there is
        (595, 600, 590, 600), (600, 600, 590, 600), (900, 600, 590, 600), // Near or behind the end
        (4, 5, 0, 5), (.nan, 600, 0, 60), (5, .nan, 0, 0), (5, .infinity, 0, 0),
    ])
    func selection_isAlwaysUsable(position: Double, duration: Double, start: Double, end: Double) {
        let selection = VideoTrimViewModel.initialSelection(
            at: CMTime(seconds: position, preferredTimescale: 600), duration: CMTime(seconds: duration, preferredTimescale: 600)
        )
        #expect(abs(selection.start.seconds - start) < 0.01 && abs(selection.end.seconds - end) < 0.01)
    }
    
    @Test
    func openingNearTheEnd_leavesRoomToMakeTheClipLonger() {
        let trim = VideoTrimViewModel(assetURL: URL(fileURLWithPath: "/none.mp4"), currentPlaybackTime: time(599), duration: time(600))
        let layout = trim.timeline.layout
        #expect(trim.startTrimTime.seconds == 590 && trim.timeline.viewport.lower == 570)
        #expect(layout.start > 100 && !layout.isStartPinned && !layout.isEndPinned)
    }
    
    /// Issue #166: VoiceOver moves the handles without dragging.
    @Test
    func handles_moveByOneSecond_withinTheVideo() {
        let trim = VideoTrimViewModel(assetURL: URL(fileURLWithPath: "/none.mp4"), currentPlaybackTime: time(0), duration: time(20))
        trim.move(.start, by: 1)
        trim.move(.end, by: -1)
        #expect(trim.startTrimTime.seconds == 1 && trim.endTrimTime.seconds == 19)
        trim.move(.start, by: -5)
        trim.move(.end, by: 5)
        #expect(trim.startTrimTime.seconds == 0 && trim.endTrimTime.seconds == 20)
        trim.move(.start, by: 50)
        #expect(trim.startTrimTime.seconds == 19)
    }
    
    // MARK: - #193
    
    @Test
    func failedSave_tellsTheUser_andCanBeTriedAgain() async throws {
        // Arrange
        let file = try await download()
        var attempts: [(URL, Double, Double)] = []
        let trim = VideoTrimViewModel(assetURL: file, currentPlaybackTime: time(5), duration: time(20)) { url, start, end in
            attempts.append((url, start.seconds, end.seconds))
            if attempts.count == 1 { throw SaveError() }
        }
        await trim.prepareForTrimming()
        var changes = 0
        let subscription = trim.objectWillChange.sink { changes += 1 }
        
        // Act
        await trim.saveTrimmedVideo()
        
        // Assert - the screen hears of it, and nothing is lost
        #expect(trim.failure?.step == .saving && trim.failure?.message.contains("The disk is full.") == true)
        #expect(changes > 0 && !trim.isSaving && !trim.isSaved)
        #expect(FileManager.default.fileExists(atPath: file.path))
        
        await trim.saveTrimmedVideo()
        #expect(trim.isSaved && trim.failure == nil)
        #expect(attempts.count == 2 && attempts[0] == attempts[1])
        subscription.cancel()
        trim.prepareForDismissal()
    }
    
    @Test
    func missingPhotoAccess_isExplained() async throws {
        let trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(5), duration: time(20)) { _, _, _ in
            throw PhotoLibrary.AccessError.denied
        }
        await trim.prepareForTrimming()
        await trim.saveTrimmedVideo()
        #expect(trim.failure?.step == .photoAccess && !trim.isSaved)
        trim.prepareForDismissal()
    }
    
    @Test
    func damagedFile_isReported() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("trim-test-\(UUID().uuidString).mp4")
        try Data(repeating: 7, count: 10_000).write(to: file)
        let trim = VideoTrimViewModel(assetURL: file, currentPlaybackTime: time(5), duration: time(20))
        await trim.prepareForTrimming()
        #expect(trim.failure?.step == .opening && !trim.isLoading)
        trim.prepareForDismissal()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
    
    /// SeinfeldComplete promises 1285 seconds and has 37.
    @Test
    func fileShorterThanPromised_canStillBeSaved() async throws {
        var saved: (Double, Double)?
        let trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(3), duration: time(1285)) { url, start, end in
            try await VideoTrimManager().withTrimmedVideo(from: url, startTime: start, endTime: end) { _ in
                saved = (start.seconds, end.seconds)
            }
        }
        await trim.prepareForTrimming()
        #expect(abs(trim.assetDuration.seconds - 20) < 0.1)
        await trim.saveTrimmedVideo()
        #expect(trim.isSaved)
        #expect(saved?.0 == 3 && abs((saved?.1 ?? 0) - 20) < 0.1)
        trim.prepareForDismissal()
    }
    
    @Test
    func endJustBehindTheFile_isNoError() async throws {
        let url = try await TestMedia.video()
        let duration = try await AVURLAsset(url: url).load(.duration)
        var isExported = false
        try await VideoTrimManager().withTrimmedVideo(from: url, startTime: time(15), endTime: duration + time(0.01)) { _ in
            isExported = true
        }
        #expect(isExported)
    }
    
    // MARK: - #115
    
    @Test
    func pictures_coverTheWholeVideo() async throws {
        let trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(2), duration: time(20))
        await trim.prepareForTrimming()
        #expect(await eventually { trim.pictures?.hasWholeVideo == true })
        #expect(trim.pictures?.failed.isEmpty == true)
        trim.prepareForDismissal()
    }
    
    /// Headphones, for example. The trim screen used to think that the video still played.
    @Test
    func playingAndPausingFromOutside_isFollowed() async throws {
        let trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(2), duration: time(20))
        await trim.prepareForTrimming()
        trim.togglePlayback()
        trim.player.pause()
        #expect(await eventually(timeout: .seconds(3)) { !trim.isPlaying })
        trim.player.play()
        #expect(await eventually(timeout: .seconds(3)) { trim.isPlaying })
        trim.prepareForDismissal()
    }
    
    // MARK: - #211
    
    /// The clip is checked where it was changed.
    @Test
    func playing_afterTheEndWasMoved_showsTheNewEnd_andGoesOnFromTheStart() async throws {
        let trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(2), duration: time(20))
        await trim.prepareForTrimming()
        trim.move(.end, by: -8)
        trim.togglePlayback()
        #expect(trim.timeline.playhead == 9 && trim.isPlaying)
        var seen: [Double] = []
        #expect(await eventually(timeout: .seconds(10)) {
            seen.append(trim.timeline.playhead)
            return trim.timeline.playhead < 4 && trim.timeline.playhead > 2.2
        })
        #expect(seen.max() ?? 0 > 11.5 && seen.max() ?? 0 <= 12, "up to the end of the clip and no further")
        #expect(!seen.contains { $0 > 4 && $0 < 9 } && seen.min() == 2 && trim.isPlaying)
        trim.prepareForDismissal()
    }
    
    @Test
    func draggingAHandle_showsThePictureOfTheCut() async throws {
        let trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(0), duration: time(20))
        await trim.prepareForTrimming()
        trim.togglePlayback()
        
        // Act
        let x = trim.timeline.layout.end + 9
        trim.touchBegan(x: x)
        #expect(trim.isPlaying, "it may be the first finger of two")
        for step in 1...20 { trim.touchMoved(x: x - CGFloat(step * 6)) }
        
        // Assert
        let end = trim.timeline.end
        #expect(!trim.isPlaying && end < 14 && trim.timeline.dragged == .end)
        // The finger rests, and the clock of the screen notices it
        #expect(await eventually(timeout: .seconds(3)) { trim.timeline.held != nil })
        #expect(trim.timeline.end == end)
        trim.touchEnded()
        #expect(trim.timeline.held == nil && trim.clock == nil && abs(trim.endTrimTime.seconds - end) < 0.001)
        #expect(await eventually { abs(trim.player.currentTime().seconds - end) < 0.002 })
        trim.prepareForDismissal()
    }
    
    @Test
    func pinchThatBeginsOnAHandle_letsTheVideoPlayOn() async throws {
        let trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(0), duration: time(20))
        await trim.prepareForTrimming()
        trim.togglePlayback()
        let x = trim.timeline.layout.end + 9
        trim.touchBegan(x: x)
        for step in 1...20 { trim.touchMoved(x: x - CGFloat(step)) }
        #expect(!trim.isPlaying && trim.canBeginTwoFingers)
        trim.twoFingersBegan(centre: 200)
        trim.twoFingersChanged(scale: 2, centre: 200, touches: 2)
        trim.touchCancelled()
        #expect(trim.isPlaying && !trim.timeline.hasChanges && abs(trim.timeline.viewport.span - 10) < 0.1)
        trim.twoFingersEnded()
        trim.prepareForDismissal()
    }
    
    // MARK: - #141
    
    @Test
    func closing_stopsEverything_andDeletesTheDownload() async throws {
        let file = try await download()
        let trim = VideoTrimViewModel(assetURL: file, currentPlaybackTime: time(2), duration: time(20))
        await trim.prepareForTrimming()
        trim.togglePlayback()
        #expect(trim.isPlaying && trim.player.rate > 0)
        trim.prepareForDismissal()
        trim.prepareForDismissal()
        #expect(!trim.isPlaying && trim.player.currentItem == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
    
    @Test
    func closedTrimScreen_isReleased() async throws {
        weak var released: VideoTrimViewModel?
        do {
            let trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(2), duration: time(20))
            await trim.prepareForTrimming()
            trim.togglePlayback()
            trim.touchBegan(x: 50) // The clock runs
            trim.prepareForDismissal()
            released = trim
        }
        #expect(await eventually { released == nil })
    }
}
