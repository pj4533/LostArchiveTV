//
//  PictureFit.swift
//  LostArchiveTV
//

import SwiftUI

/// Makes the picture as large as its place allows, and not the file, when the file has black bars.
///
/// The view of the player is not larger than its place, so that the subtitles of the system and its controls stay on screen.
/// The video fills that view, which pushes the part of the bars out of it that has no room.
enum PictureFit {
    /// Less than this is not worth a change.
    private static let leastGain = 1.02

    /// - Parameter mayStickOut: whether the view may be wider than `area`, when that is the whole width of the screen and the system's
    ///   controls are off. A view that is filled loses something in one direction only, so a picture with bars on all sides needs that.
    ///   What sticks out is black.
    /// - Returns: where the player's view goes, whether the video fills it, and how much larger that makes the video.
    static func place(_ crop: PictureCrop?, in area: CGRect, mayStickOut: Bool = false) -> (frame: CGRect, fills: Bool, zoom: CGFloat) {
        guard let crop, crop.aspect > 0, area.width > 0, area.height > 0 else { return (area, false, 1) }
        let atFullHeight = area.height * crop.aspect
        // The width of the file when all of it fits, and when just the picture does
        let whole = min(area.width, atFullHeight)
        var width = min(area.width / (1 - 2 * crop.x), atFullHeight / (1 - 2 * crop.y))
        let inOneDirection = max(area.width, atFullHeight), sticksOut = mayStickOut && width > inOneDirection
        if !sticksOut { width = min(width, inOneDirection) }
        guard width / whole >= leastGain else { return (area, false, 1) }
        let size = CGSize(width: sticksOut ? width : min(width, area.width), height: min(width / crop.aspect, area.height))
        return (CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height), true, width / whole)
    }

    /// - Parameter shown: the crop that `area` shows, and `zoom` what comes of it.
    /// - Returns: nil when the size has not changed while somebody watched.
    static func change(_ shown: ShownCrop, zoom: CGFloat, in area: CGRect, mayStickOut: Bool, reducesMotion: Bool) -> Change? {
        guard shown.hasChanged else { return nil }
        guard shown.grows, !reducesMotion else { return Change(zoom: zoom, from: 1) }
        return Change(zoom: zoom, from: min(1, place(shown.former, in: area, mayStickOut: mayStickOut).zoom / zoom))
    }

    /// Another size of the video, while somebody watches.
    struct Change: Equatable {
        /// See `place`.
        var zoom: CGFloat
        /// How large it was before it grew, as a part of its size now. 1 when it has the new size at once.
        var from: CGFloat
    }
}

/// The crop that a page shows, and what it belongs to.
struct ShownCrop: Equatable {
    var file: String?
    var area = CGSize.zero
    var crop: PictureCrop?
    /// It has changed while somebody watched.
    var hasChanged = false
    /// The last change made the picture larger while somebody watched, so it has to be a calm one.
    var grows = false
    /// The crop before that.
    var former: PictureCrop?

    /// While somebody watches, the video grows once at most, and only when the film itself was looked at. It never becomes smaller and
    /// then larger again. A crop that turned out to cut off a part of the picture ends at once.
    ///
    /// - Parameters:
    ///   - offered: what is known now, for the place that the page has now.
    ///   - areStill: whether the pages are at rest, so that the neighbours are off screen.
    ///   - showsFilm: whether the page shows a picture of the film itself.
    ///   - mayGrow: whether nothing is in the bars at this moment, see `QueueSlot.isCropSeen`.
    func next(_ offered: ShownCrop, isCurrent: Bool, areStill: Bool, showsFilm: Bool, mayGrow: Bool) -> ShownCrop {
        // Another copy of the video can have other bars, and when the phone turns everything changes its size anyway
        if file != offered.file || area != offered.area { return offered }
        guard isCurrent ? showsFilm : !areStill else { return offered }
        // The moving pages come to rest within a moment
        guard areStill else { return self }
        if let crop {
            let left = crop.limited(to: offered.crop)
            if (left?.x ?? 0) < crop.x || (left?.y ?? 0) < crop.y { return ShownCrop(file: file, area: area, crop: left, hasChanged: true) }
        }
        guard mayGrow, !hasChanged, let new = offered.crop, new.x > crop?.x ?? 0 || new.y > crop?.y ?? 0 else { return self }
        return ShownCrop(file: file, area: area, crop: new, hasChanged: true, grows: true, former: crop)
    }
}

/// Puts the video of a page into its place, without its black bars where they are known.
struct PicturePlace<Content: View>: View {
    @ObservedObject var slot: QueueSlot
    let isCurrent: Bool
    /// The player shows its picture.
    let hasPicture: Bool
    /// See `PictureFit.place`.
    var mayStickOut = false
    /// - Parameters:
    ///   - raised: how far the lower edge of the video's view is above that of its place.
    ///   - change: see `PictureFit.change`.
    @ViewBuilder let content: (_ fills: Bool, _ raised: CGFloat, _ change: PictureFit.Change?) -> Content

    @Environment(\.pagesAreStill) private var pagesAreStill
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var shown = ShownCrop()

    var body: some View {
        GeometryReader { geometry in
            let shown = shown.next(ShownCrop(file: slot.video?.mp4File.name, area: geometry.size, crop: slot.crop), isCurrent: isCurrent,
                                   areStill: pagesAreStill, showsFilm: hasPicture || slot.picture != nil, mayGrow: slot.isCropSeen)
            let area = CGRect(origin: .zero, size: geometry.size), place = PictureFit.place(shown.crop, in: area, mayStickOut: mayStickOut)
            let change = PictureFit.change(shown, zoom: place.zoom, in: area, mayStickOut: mayStickOut, reducesMotion: reducesMotion)
            ZStack { content(place.fills, geometry.size.height - place.frame.maxY, change) }
                .frame(width: place.frame.width, height: place.frame.height)
                .offset(x: place.frame.minX, y: place.frame.minY)
                .onChange(of: shown, initial: true) { self.shown = shown }
        }
    }
}

extension EnvironmentValues {
    /// False while the pages of a feed move, when two of them are on screen.
    @Entry var pagesAreStill = true
}
