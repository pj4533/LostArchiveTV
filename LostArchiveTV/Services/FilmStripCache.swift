//
//  FilmStripCache.swift
//  LostArchiveTV
//

import AVFoundation
import Observation
import UIKit

/// The pictures of the strip.
///
/// Coarse ones of the whole video are made once and stay. Closer ones are made for what is visible, and the ones that were not
/// drawn for the longest time go first. So there is a picture everywhere, and a better one soon after.
@MainActor
@Observable
final class FilmStripCache {
    typealias Key = FilmStripTiles.Key

    static let pictureHeight: CGFloat = 48
    /// Closer pictures, besides the coarse ones. About 25 MB.
    static let limit = 160

    private var images: [Key: CGImage] = [:]
    @ObservationIgnored private let duration: Double
    @ObservationIgnored private let base: [Key]
    @ObservationIgnored private let baseLevel: Int
    @ObservationIgnored private let makeGenerator: @MainActor () -> AVAssetImageGenerator
    @ObservationIgnored private var baseTask: Task<Void, Never>?
    @ObservationIgnored private var closeTask: Task<Void, Never>?
    /// What `closeTask` still has to bring
    @ObservationIgnored private var expected: Set<Key> = []
    @ObservationIgnored private var wanted: Set<Key> = []
    /// Damaged places have no picture. They are not asked for again.
    @ObservationIgnored private(set) var failed: Set<Key> = []
    @ObservationIgnored private var lastDrawn: [Key: Int] = [:]
    @ObservationIgnored private var drawings = 0
    @ObservationIgnored private var memoryWarning: NSObjectProtocol?

    init(asset: AVAsset, duration: Double, scale: CGFloat = UITraitCollection.current.displayScale) {
        self.duration = duration
        base = FilmStripTiles.base(duration: duration)
        baseLevel = FilmStripTiles.baseLevel(duration: duration)
        makeGenerator = {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 0, height: Self.pictureHeight * max(1, scale))
            return generator
        }
        memoryWarning = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.freeMemory() }
        }
        baseTask = load(base)
    }

    isolated deinit {
        close()
    }

    var hasWholeVideo: Bool { !base.isEmpty && base.allSatisfy { images[$0] != nil || failed.contains($0) } }
    var keys: Set<Key> { Set(images.keys) }

    /// The best picture there is for this place
    func image(for key: Key) -> CGImage? {
        guard let found = ([key] + FilmStripTiles.fallbacks(for: key, duration: duration)).first(where: { images[$0] != nil }) else { return nil }
        drawings += 1
        lastDrawn[found] = drawings
        return images[found]
    }

    /// Makes the pictures that are missing, in this order. What was asked for before and has not come is not made any more.
    func want(_ keys: [Key]) {
        // Coarser ones than those of the whole video would show nothing more
        let keys = keys.filter { $0.level < baseLevel }
        wanted = Set(keys)
        let missing = keys.filter { images[$0] == nil && !failed.contains($0) }.prefix(Self.limit)
        guard !expected.isSuperset(of: missing) else { return }
        closeTask?.cancel()
        expected = Set(missing)
        closeTask = load(Array(missing))
    }

    func close() {
        baseTask?.cancel()
        closeTask?.cancel()
        if let memoryWarning { NotificationCenter.default.removeObserver(memoryWarning) }
        memoryWarning = nil
        images = [:]
        lastDrawn = [:]
        expected = []
    }

    // MARK: - Loading

    private func load(_ keys: [Key]) -> Task<Void, Never>? {
        guard let seconds = keys.first?.seconds else { return nil }
        let generator = makeGenerator()
        // A picture from the neighbourhood is up to ten times quicker than the exact one. Seconds are looked at closely.
        let tolerance = CMTime(seconds: seconds > 1 ? seconds : 0.3, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let times = keys.map { CMTime(seconds: FilmStripTiles.time(of: $0, duration: duration), preferredTimescale: 600) }
        let places = Dictionary(zip(times, keys), uniquingKeysWith: { first, _ in first })

        return Task { [weak self] in
            await withTaskCancellationHandler {
                for await result in generator.images(for: times) {
                    guard !Task.isCancelled else { return }
                    guard let key = places[result.requestedTime] else { continue }
                    self?.add(try? result.image, for: key)
                }
            } onCancel: {
                generator.cancelAllCGImageGeneration()
            }
        }
    }

    private func add(_ image: CGImage?, for key: Key) {
        expected.remove(key)
        guard let image else {
            failed.insert(key)
            return
        }
        drawings += 1
        lastDrawn[key] = drawings
        images[key] = image
        keep(Self.limit)
    }

    private func keep(_ count: Int) {
        let close = images.keys.filter { $0.level != baseLevel }
        guard close.count > count else { return }
        for key in close.sorted(by: { lastDrawn[$0, default: 0] < lastDrawn[$1, default: 0] }).prefix(close.count - count) {
            images[key] = nil
            lastDrawn[key] = nil
        }
    }

    private func freeMemory() {
        images = images.filter { $0.key.level == baseLevel || wanted.contains($0.key) }
    }
}
