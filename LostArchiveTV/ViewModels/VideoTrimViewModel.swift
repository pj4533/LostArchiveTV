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
    
    /// The downloaded file. Deleted by `prepareForDismissal()`.
    let assetURL: URL
    /// What the player on screen said until the file is open, then what the file says.
    @Published private(set) var assetDuration: CMTime
    
    /// The selection, the playhead and what the strip shows. Changed only through `change`.
    @Published var timeline: TrimTimeline
    /// The pictures of the strip, once the file is open
    @Published private(set) var pictures: FilmStripCache?
    @Published var isPlaying = false
    @Published private(set) var isSaving = false
    @Published private(set) var isSaved = false
    @Published private(set) var isLoading = true
    @Published var failure: Failure?
    
    let seeker: FrameSeeker
    let haptics = TrimHaptics()
    /// Runs while a finger is on the strip
    var clock: Task<Void, Never>?
    var pictureTask: Task<Void, Never>?
    /// How many times playing began somewhere else, and how many of these the player has reached
    var seeks = 0
    var arrivals = 0
    private var timeObserver: Any?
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
        timeline = TrimTimeline(duration: duration.seconds, selection: selection.start.seconds...selection.end.seconds)
        seeker = FrameSeeker(player: player)
    }
    
    // For saving
    var startTrimTime: CMTime { CMTime(seconds: timeline.start, preferredTimescale: 600) }
    var endTrimTime: CMTime { CMTime(seconds: timeline.end, preferredTimescale: 600) }
    var currentTime: CMTime { CMTime(seconds: timeline.playhead, preferredTimescale: 600) }
    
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
        timeline = TrimTimeline(duration: duration.seconds, selection: selection.start.seconds...selection.end.seconds, width: timeline.width)
        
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
        // When it is paused and started again at once, as by a pinch, iOS 26 tells of the pause late. Only what lasts counts.
        player.publisher(for: \.rate)
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.followPlayer() }
            .store(in: &subscriptions)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.followPlayhead(time) }
        }
        pictures = FilmStripCache(asset: asset, duration: duration.seconds)
        loadPictures(after: .zero)
    }
    
    // MARK: - Saving
    
    /// Saves the selected part to Photos. `isSaved` or `failure` tell how it ended.
    func saveTrimmedVideo() async {
        guard !isSaving, !isLoading, !isDismissed else { return }
        letGo()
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
        clock?.cancel()
        pictureTask?.cancel()
        subscriptions = []
        seeker.stop()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.replaceCurrentItem(with: nil)
        pictures?.close()
        pictures = nil
        try? FileManager.default.removeItem(at: assetURL)
    }
}
