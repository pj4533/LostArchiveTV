import Foundation
import AVFoundation
import Combine
import SwiftUI
import OSLog

/// Lets the user choose a part of a downloaded video and saves it to Photos.
///
/// It has its own player on the downloaded file. The feed keeps its player as it was, and trimming needs no network.
@MainActor
class VideoTrimViewModel: ObservableObject {
    /// Saves the part of the file between two times.
    typealias Save = (_ file: URL, _ start: CMTime, _ end: CMTime) async throws -> Void
    
    /// What went wrong, in words for the user.
    struct Failure {
        enum Step { case opening, saving, photoAccess }
        let step: Step
        let message: String
        
        var title: String {
            switch step {
            case .opening: return "Could Not Open Video"
            case .saving: return "Could Not Save Clip"
            case .photoAccess: return "No Access to Photos"
            }
        }
    }
    
    let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "trimming")
    let player = AVPlayer()
    
    // Timer to update the playhead position
    var playheadUpdateTimer: Timer?
    
    /// The downloaded file. Deleted by `prepareForDismissal()`.
    let assetURL: URL
    /// What the player on screen said until the file is open, then what the file says.
    @Published private(set) var assetDuration: CMTime
    
    // Trimming properties
    @Published var isPlaying = false
    @Published var shouldShowPlayButton = true
    @Published var currentTime: CMTime
    @Published var startTrimTime: CMTime
    @Published var endTrimTime: CMTime
    @Published private(set) var isSaving = false
    @Published private(set) var isSaved = false
    @Published private(set) var isLoading = true
    @Published var failure: Failure?
    
    /// Pictures of the visible part of the timeline, in equal steps. Nil where there is none yet.
    @Published var thumbnails: [UIImage?] = []
    
    // Handle dragging state 
    @Published var isDraggingLeftHandle = false
    @Published var isDraggingRightHandle = false
    
    // Track which handle was last dragged
    var lastDraggedRightHandle = false
    
    var timelineManager: TimelineManager
    var thumbnailTask: Task<Void, Never>?
    private let playbackTime: CMTime
    private let audioSessionManager = AudioSessionManager()
    private let save: Save
    private var subscriptions: Set<AnyCancellable> = []
    private var isPrepared = false
    private var isDismissed = false
    
    init(assetURL: URL, currentPlaybackTime: CMTime, duration: CMTime, save: @escaping Save = { file, start, end in
        try await VideoExportService().exportAndSaveVideo(localFileURL: file, startTime: start, endTime: end)
    }) {
        self.assetURL = assetURL
        self.save = save
        playbackTime = currentPlaybackTime
        assetDuration = duration
        let selection = Self.initialSelection(at: currentPlaybackTime, duration: duration)
        startTrimTime = selection.start
        endTrimTime = selection.end
        currentTime = selection.start
        timelineManager = TimelineManager(startTrimTime: selection.start, endTrimTime: selection.end,
                                          currentTime: selection.start, assetDuration: duration)
        connectTimeline()
    }
    
    /// A minute from the place where the user was, or what is left of the video. Near the end that is moved back,
    /// so that there is something to choose from.
    static func initialSelection(at time: CMTime, duration: CMTime) -> (start: CMTime, end: CMTime) {
        let total = duration.seconds.isFinite ? max(0, duration.seconds) : 0
        let latest = max(0, total - shortestSelection)
        let start = time.seconds.isFinite ? min(max(0, time.seconds), latest) : 0
        return (CMTime(seconds: start, preferredTimescale: 600),
                CMTime(seconds: min(total, start + 60), preferredTimescale: 600))
    }
    
    private static let shortestSelection = 10.0
    
    private func connectTimeline() {
        timelineManager.onUpdateStartTime = { [weak self] in self?.startTrimTime = $0 }
        timelineManager.onUpdateEndTime = { [weak self] in self?.endTrimTime = $0 }
        timelineManager.onSeekToTime = { [weak self] in self?.seekToTime($0, fromHandleDrag: $1) }
    }
    
    // MARK: - Opening
    
    /// Opens the downloaded file.
    func prepareForTrimming() async {
        guard !isPrepared else { return }
        isPrepared = true
        do {
            let asset = AVURLAsset(url: assetURL)
            let (duration, isPlayable) = try await asset.load(.duration, .isPlayable)
            guard isPlayable, duration.seconds.isFinite, duration.seconds > 0 else { throw CocoaError(.fileReadCorruptFile) }
            guard !isDismissed else { return }
            open(asset, duration: duration)
            await player.seek(to: startTrimTime, toleranceBefore: .zero, toleranceAfter: .zero)
        } catch {
            guard !isDismissed else { return }
            logger.error("Could not open the video for trimming: \(error.localizedDescription)")
            failure = Failure(step: .opening, message: "The downloaded video cannot be opened. Close this screen and try again.")
        }
        isLoading = false
    }
    
    private func open(_ asset: AVURLAsset, duration: CMTime) {
        // The file knows best: a stream can promise more than there is
        assetDuration = duration
        let selection = Self.initialSelection(at: playbackTime, duration: duration)
        startTrimTime = selection.start
        endTrimTime = selection.end
        currentTime = selection.start
        timelineManager = TimelineManager(startTrimTime: selection.start, endTrimTime: selection.end,
                                          currentTime: selection.start, assetDuration: duration)
        connectTimeline()
        
        let item = AVPlayerItem(asset: asset)
        player.actionAtItemEnd = .pause
        player.replaceCurrentItem(with: item)
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.playFromStart() }
            .store(in: &subscriptions)
        // A phone call, for example
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.pause() }
            .store(in: &subscriptions)
        player.publisher(for: \.rate)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.followPlayer() }
            .store(in: &subscriptions)
        generateThumbnails(from: asset)
    }
    
    // MARK: - Saving
    
    /// Saves the selected part to Photos. `isSaved` or `failure` tell how it ended.
    func saveTrimmedVideo() async {
        guard !isSaving, !isLoading, !isDismissed else { return }
        pause()
        failure = nil
        isSaving = true
        do {
            try await BackgroundTime.extend("Save clip") {
                try await save(assetURL, startTrimTime, endTrimTime)
            }
            isSaved = true
        } catch PhotoLibrary.AccessError.denied {
            failure = Failure(step: .photoAccess, message: "Allow LATV to add to your photos in Settings, then save again.")
        } catch {
            logger.error("Saving the clip failed: \(error.localizedDescription)")
            failure = Failure(step: .saving, message: "\(error.localizedDescription) Your selection is still here.")
        }
        isSaving = false
    }
    
    // MARK: - Playing
    
    func configureAudio() { audioSessionManager.configureForPlayback() }
    
    // MARK: - Closing
    
    /// Call this when the screen has gone, however it was closed. Stops everything and deletes the download.
    func prepareForDismissal() {
        guard !isDismissed else { return }
        isDismissed = true
        pause()
        thumbnailTask?.cancel()
        subscriptions = []
        player.replaceCurrentItem(with: nil)
        thumbnails = []
        try? FileManager.default.removeItem(at: assetURL)
    }
    
    deinit { playheadUpdateTimer?.invalidate() }
}
