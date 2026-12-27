//
//  TrimStrip.swift
//  LostArchiveTV
//

import SwiftUI

/// The film with the handles and the playhead. It only draws: fingers are in `TrimStripGestures`.
///
/// Animated through the visible part of the video, so that everything on the strip moves together and what is held stays in place.
struct TrimStrip: View, Animatable {
    static let height: CGFloat = 48

    var viewport: TimelineViewport
    let start: Double
    let end: Double
    let playhead: Double
    let duration: Double
    let dragged: TrimTimeline.Grip?
    /// Of the film, without the room for the handles on both sides
    let width: CGFloat
    let pictures: FilmStripCache?

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(viewport.lower, viewport.upper) }
        set { viewport = TimelineViewport(lower: newValue.first, upper: newValue.second) }
    }

    var body: some View {
        let layout = TrimLayout(viewport: viewport, start: start, end: end, playhead: playhead, width: width)
        ZStack(alignment: .topLeading) {
            FilmStripView(viewport: viewport, duration: duration, width: width, pictures: pictures)
            dimmed(from: 0, to: layout.start)
            dimmed(from: layout.end, to: width)
            edge(layout).offset(x: layout.start)
            edge(layout).offset(x: layout.start, y: Self.height - 3)
            TrimHandle(isStart: true, isPinned: layout.isStartPinned)
                .offset(x: layout.start - TrimLayout.handleWidth)
            TrimHandle(isStart: false, isPinned: layout.isEndPinned)
                .offset(x: layout.end)
            if let x = layout.playhead, dragged != .start, dragged != .end {
                Capsule()
                    .fill(.white)
                    .frame(width: 4, height: Self.height + 8)
                    .shadow(color: .black.opacity(0.4), radius: 1)
                    .offset(x: x - 2, y: -4)
            }
        }
        .frame(width: width, height: Self.height, alignment: .topLeading)
        // The animation is that of the visible part. Nothing here moves by itself as well.
        .transaction { $0.animation = nil }
        .accessibilityHidden(true)
    }

    private func dimmed(from left: CGFloat, to right: CGFloat) -> some View {
        Color.black.opacity(0.55)
            .frame(width: max(0, right - left), height: Self.height)
            .offset(x: left)
    }

    private func edge(_ layout: TrimLayout) -> some View {
        Color.yellow.frame(width: max(0, layout.end - layout.start), height: 3)
    }
}

private struct TrimHandle: View {
    let isStart: Bool
    /// Its time is out of view. It waits at the edge.
    let isPinned: Bool

    var body: some View {
        let radius = isStart ? RectangleCornerRadii(topLeading: 6, bottomLeading: 6) : RectangleCornerRadii(bottomTrailing: 6, topTrailing: 6)
        UnevenRoundedRectangle(cornerRadii: radius)
            // Mixed with black instead of transparent: the film would shine through
            .fill(isPinned ? Color.yellow.mix(with: .black, by: 0.4) : .yellow)
            .overlay {
                Image(systemName: isStart ? "chevron.compact.left" : "chevron.compact.right")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.black)
            }
            .frame(width: TrimLayout.handleWidth, height: TrimStrip.height)
    }
}

/// The pictures of the visible part. Drawn in one go, because all of them change while the strip is zoomed.
private struct FilmStripView: View {
    let viewport: TimelineViewport
    let duration: Double
    let width: CGFloat
    let pictures: FilmStripCache?

    var body: some View {
        let tiles = FilmStripTiles.visible(in: viewport, width: width, duration: duration)
            .map { (place: place(of: $0), picture: pictures?.image(for: $0)) }
        Canvas { context, size in
            // The film ends where the video does
            let left = max(0, viewport.x(of: 0, width: width)), right = min(size.width, viewport.x(of: duration, width: width))
            let film = CGRect(x: left, y: 0, width: max(0, right - left), height: size.height)
            context.clip(to: Path(roundedRect: film, cornerRadius: 4))
            context.fill(Path(film), with: .color(.white.opacity(0.15)))
            for tile in tiles {
                guard let picture = tile.picture, picture.height > 0 else { continue }
                var part = context
                part.clip(to: Path(tile.place))
                part.draw(Image(decorative: picture, scale: 1), in: tile.place.filled(by: CGSize(width: picture.width, height: picture.height)))
            }
        }
        .frame(width: width, height: TrimStrip.height)
    }

    private func place(of key: FilmStripTiles.Key) -> CGRect {
        let left = viewport.x(of: key.start, width: width), right = viewport.x(of: key.start + key.seconds, width: width)
        // A hair wider, or thin lines show between them
        return CGRect(x: left, y: 0, width: right - left + 0.5, height: TrimStrip.height)
    }
}

private extension CGRect {
    /// The smallest rectangle of this shape that leaves nothing free, around the same middle
    func filled(by size: CGSize) -> CGRect {
        let scale = max(width / size.width, height / size.height)
        let (width, height) = (size.width * scale, size.height * scale)
        return CGRect(x: midX - width / 2, y: midY - height / 2, width: width, height: height)
    }
}
