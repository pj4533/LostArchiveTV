//
//  VideoTrimViewModelTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Combine
import Testing
@testable import LATV

extension QueueSuites {
@MainActor
struct VideoTrimViewModelTests {
    private struct SaveError: LocalizedError {
        var errorDescription: String? { "The disk is full." }
    }
    
    /// A copy, because the trim screen deletes its file.
    private func download(_ video: URL? = nil) async throws -> URL {
        let source = if let video { video } else { try await TestMedia.video() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("trim-test-\(UUID().uuidString).mp4")
        try FileManager.default.copyItem(at: source, to: file)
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
    
    /// The heights of the sheet: phones on their side, low windows of an iPad, then an iPad and upright phones.
    @Test(arguments: [(375.0, true), (440, true), (462, true), (600, false), (778, false), (1150, false)])
    func layout_followsTheHeight(height: Double, isLow: Bool) {
        #expect(VideoTrimView.isLow(height) == isLow)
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
        #expect(!trim.isPlaying && trim.timeline.end < 14 && trim.timeline.dragged == .end)
        // The finger rests, and the clock of the screen notices it
        #expect(await eventually(timeout: .seconds(3)) { trim.timeline.held != nil })
        let end = trim.timeline.end
        #expect(abs(trim.timeline.layout.end + 9 - (x - 120)) < 0.5, "the handle is under the finger")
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
        trim.secondFinger(isDown: true)
        #expect(!trim.isPlaying && trim.canBeginTwoFingers)
        trim.twoFingersBegan(centre: 200)
        trim.twoFingersChanged(scale: 2, centre: 200, touches: 2)
        trim.touchCancelled()
        #expect(trim.isPlaying && !trim.timeline.hasChanges && abs(trim.timeline.viewport.span - 10) < 0.1)
        trim.twoFingersEnded()
        trim.prepareForDismissal()
    }
    
    /// The first finger had moved the picture behind the end of the clip. On the way back the player still told that time, so the clip
    /// began again.
    @Test
    func pinchDuringPlaying_goesOnWhereItWas() async throws {
        // Arrange - the clip goes from 2 to 12 and plays from 9
        let trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(2), duration: time(20))
        await trim.prepareForTrimming()
        trim.move(.end, by: -8)
        trim.togglePlayback()
        #expect(await eventually { trim.timeline.playhead > 9.2 })
        
        // Act
        let x = trim.timeline.viewport.x(of: 17, width: trim.timeline.width)
        trim.touchBegan(x: x)
        for step in 1...6 { trim.touchMoved(x: x + CGFloat(step)) }
        #expect(trim.timeline.playhead > 16 && !trim.isPlaying)
        trim.secondFinger(isDown: true)
        trim.twoFingersBegan(centre: 200)
        
        // Assert
        #expect(trim.isPlaying)
        await always("near the old place", for: 1) { trim.timeline.playhead > 9 && trim.timeline.playhead < 12 }
        #expect(await eventually { trim.timeline.playhead > 9.5 })
        #expect(trim.isPlaying)
        trim.prepareForDismissal()
    }
    
    /// A strip that got wider showed the coarser pictures until it was zoomed or scrolled.
    @Test
    func turningThePhone_loadsCloserPictures() async throws {
        let video = try await QueueTestClips.shared.clip(seconds: 240) // 8 seconds for each picture of the whole
        let trim = VideoTrimViewModel(assetURL: try await download(video), currentPlaybackTime: time(100), duration: time(240))
        await trim.prepareForTrimming()
        trim.twoFingersBegan(centre: 167)
        trim.twoFingersChanged(scale: 180.0 / 45, centre: 167, touches: 2)
        trim.twoFingersEnded()
        #expect(await eventually { trim.pictures?.hasWholeVideo == true })
        await always("coarse ones are enough", for: 0.4) { trim.pictures?.keys.contains { $0.level == 2 } == false }
        
        let visible = trim.timeline.viewport
        trim.setStripWidth(700)
        #expect(trim.timeline.viewport == visible)
        #expect(await eventually { trim.pictures?.keys.contains { $0.level == 2 } == true })
        trim.prepareForDismissal()
    }
    
    /// Save can be tapped with a second finger while one is on the strip.
    @Test
    func saving_endsTheTouch_andKeepsWhatItChose() async throws {
        // Arrange
        var saved: [Double] = []
        var trim: VideoTrimViewModel?
        trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(0), duration: time(20)) { _, _, end in
            saved.append(end.seconds)
            trim?.touchMoved(x: 20)
            trim?.touchBegan(x: 100)
            try await Task.sleep(for: .milliseconds(700))
            throw SaveError()
        }
        let screen = try #require(trim)
        await screen.prepareForTrimming()
        let x = screen.timeline.layout.end + 9
        screen.touchBegan(x: x)
        for step in 1...20 { screen.touchMoved(x: x - CGFloat(step * 6)) }
        
        // Act
        await screen.saveTrimmedVideo()
        screen.touchCancelled() // UIKit may still say it
        
        // Assert
        #expect(screen.failure?.step == .saving && screen.timeline.touch == nil && screen.clock == nil && screen.timeline.held == nil)
        #expect(saved.count == 1 && abs((saved.first ?? 0) - screen.timeline.end) < 0.001 && screen.timeline.end < 14)
        screen.touchBegan(x: 100)
        #expect(screen.timeline.touch != nil, "the strip works again")
        screen.prepareForDismissal()
        trim = nil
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
}
