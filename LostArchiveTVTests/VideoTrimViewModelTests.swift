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
    func timelineNearTheEnd_leavesRoomToMakeTheClipLonger() {
        let trim = VideoTrimViewModel(assetURL: URL(fileURLWithPath: "/none.mp4"), currentPlaybackTime: time(599), duration: time(600))
        let window = trim.calculateVisibleTimeWindow()
        #expect(window == (575, 600))
        trim.startLeftHandleDrag(position: 0)
        trim.updateLeftHandleDrag(currentPosition: 0, timelineWidth: 300)
        trim.endLeftHandleDrag()
        #expect(trim.startTrimTime.seconds == 575 && trim.currentTime.seconds == 575)
    }
    
    /// Issue #166: VoiceOver moves the handles without dragging.
    @Test
    func handles_moveByOneSecond_withinTheVideo() {
        let trim = VideoTrimViewModel(assetURL: URL(fileURLWithPath: "/none.mp4"), currentPlaybackTime: time(0), duration: time(20))
        trim.moveStart(by: 1)
        trim.moveEnd(by: -1)
        #expect(trim.startTrimTime.seconds == 1 && trim.endTrimTime.seconds == 19)
        trim.moveStart(by: -5)
        trim.moveEnd(by: 5)
        #expect(trim.startTrimTime.seconds == 0 && trim.endTrimTime.seconds == 20)
        trim.moveStart(by: 50)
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
    func thumbnails_coverTheVisiblePart() async throws {
        let trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(2), duration: time(20))
        await trim.prepareForTrimming()
        #expect(await eventually { !trim.thumbnails.isEmpty && trim.thumbnails.allSatisfy { $0 != nil } })
        trim.prepareForDismissal()
    }
    
    /// The controls of the system on the video used to leave the trim screen thinking that it still played.
    @Test
    func controlsOnTheVideo_areFollowed() async throws {
        let trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(2), duration: time(20))
        await trim.prepareForTrimming()
        trim.togglePlayback()
        trim.player.pause()
        #expect(await eventually(timeout: .seconds(3)) { !trim.isPlaying && trim.shouldShowPlayButton && trim.playheadUpdateTimer == nil })
        trim.player.play()
        #expect(await eventually(timeout: .seconds(3)) { trim.isPlaying && trim.playheadUpdateTimer != nil })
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
        #expect(!trim.isPlaying && trim.player.currentItem == nil && trim.playheadUpdateTimer == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
    
    @Test
    func closedTrimScreen_isReleased() async throws {
        weak var released: VideoTrimViewModel?
        do {
            let trim = VideoTrimViewModel(assetURL: try await download(), currentPlaybackTime: time(2), duration: time(20))
            await trim.prepareForTrimming()
            trim.togglePlayback()
            trim.prepareForDismissal()
            released = trim
        }
        #expect(await eventually { released == nil })
    }
}
