//
//  PictureWatch.swift
//  LostArchiveTV
//

import AVFoundation

/// Looks at a film with black bars while it plays, and a little ahead of what is on screen. The Archive's small pictures can miss a
/// text in a bar, or a scene in another shape. Here it is found before it is shown.
///
/// Only for films with proven bars, whether they are cut off already or not: the player keeps about eight more decoded pictures for
/// this, 25 MB for a film of 1920 by 1080 and 3 MB for one of 640 by 360.
@MainActor
final class PictureWatch {
    /// How far ahead it looks, in seconds of film at the normal speed. The player decodes that far when it is asked to.
    nonisolated private static let lead = 1.5
    /// Added while playback starts, the output makes the player begin again, which takes 0.1 to 0.3 s. After that nothing is lost.
    private static let startTime = 1.0
    /// More than this would be too much to keep.
    private static let widest = 1920.0

    private let item: AVPlayerItem
    private let queue = DispatchQueue(label: "PictureWatch", qos: .userInitiated)
    private var output: AVPlayerItemVideoOutput?
    private var playsSince: Double?
    private var lastCall = -Double.infinity
    private var isLooking = false
    /// A picture that was looked at, and where it is in the film. Without bars when it is black.
    private struct Look {
        let time: Double, bars: PictureBars?
    }
    /// The last ones. Those from ahead tell what is on screen a little later.
    private var looks: [Look] = []
    /// Two looks are up to half a second of film apart, at double speed.
    private static let nearby = 0.3, mostLooks = 40

    var isOn: Bool { output != nil }

    init(_ item: AVPlayerItem) { self.item = item }

    /// How long the film plays, without a break. Call this or `look` again and again while it does, and only then. Nothing is looked at.
    @discardableResult
    func keepTime() -> Double {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastCall > Self.startTime { playsSince = nil }
        lastCall = now
        let since = playsSince ?? now
        playsSince = since
        return now - since
    }

    /// - Parameters:
    ///   - alsoNow: whether to look at the picture on screen as well.
    ///   - found: gets the bars of every picture that is not black, and whether both the picture on screen and the one ahead
    ///     are known. A film that is too wide is not looked at, and its small pictures have to do.
    func look(rate: Double, alsoNow: Bool, then found: @escaping @MainActor (_ bars: [PictureBars], _ isAll: Bool) -> Void) {
        let time = keepTime()
        guard let output else {
            guard time >= Self.startTime else { return }
            if item.presentationSize.width <= Self.widest { addOutput() } else if alsoNow { found([], true) }
            return
        }
        guard !isLooking else { return }
        isLooking = true
        queue.async { [weak self, item] in
            let place = item.currentTime(), ahead = CMTime(seconds: Self.lead * max(1, rate), preferredTimescale: 600)
            func look(at time: CMTime) -> Look? {
                output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil).flatMap { PixelBlock($0) }.map { Look(time: time.seconds, bars: PictureBars($0)) }
            }
            // The output forgets what lies before the picture that it was asked for last
            let shown = alsoNow ? look(at: place) : nil
            // Nothing that far ahead when little is loaded, or near the end
            let next = look(at: place + ahead), instead = next == nil && !alsoNow ? look(at: place) : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isLooking = false
                    guard self.output === output else { return }
                    let new = [shown ?? instead, next].compactMap { $0 }
                    // Somebody looked at the picture on screen when it was still ahead
                    let now = shown ?? self.looks.last { abs($0.time - place.seconds) <= Self.nearby }
                    self.looks = (self.looks + new).suffix(Self.mostLooks)
                    found((new + (shown == nil ? [now].compactMap { $0 } : [])).compactMap(\.bars), now != nil && next != nil)
                }
            }
        }
    }

    private func addOutput() {
        let kinds = [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kinds])
        item.add(output)
        self.output = output
    }

    /// When the player goes, a moment after somebody has left the film, or before the trim screen takes it over. Not when the film pauses: the user can be moving the time line then,
    /// and a seek never calls back when its output is taken away.
    func end() {
        output.map(item.remove)
        output = nil
        playsSince = nil
    }
}

extension PixelBlock {
    /// How bright a decoded picture is. As in its other forms, black is 0.
    init?(_ picture: CVPixelBuffer) {
        let kind = CVPixelBufferGetPixelFormatType(picture)
        guard kind == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || kind == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
              CVPixelBufferLockBaseAddress(picture, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(picture, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(picture, 0), height = CVPixelBufferGetHeightOfPlane(picture, 0)
        let line = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        let isFull = kind == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        // From 16...235, which most films use
        let levels = (0...255).map { (level: Int) -> UInt8 in isFull ? UInt8(level) : UInt8(clamping: (level - 16) * 255 / 219) }
        let source = UnsafeRawBufferPointer(start: base, count: line * height)
        self.init(width: width, height: height, pixels: [UInt8](unsafeUninitializedCapacity: width * height) { grey, count in
            for row in 0..<height {
                for column in 0..<width { grey[row * width + column] = levels[Int(source[row * line + column])] }
            }
            count = width * height
        })
    }
}
