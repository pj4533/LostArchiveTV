//
//  TrimOverviewLine.swift
//  LostArchiveTV
//

import SwiftUI

/// Where the visible part and the selection are in the whole video.
struct TrimOverviewLine: View, Animatable {
    static let height: CGFloat = 4

    var viewport: TimelineViewport
    let start: Double
    let end: Double
    let duration: Double
    let width: CGFloat

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(viewport.lower, viewport.upper) }
        set { viewport = TimelineViewport(lower: newValue.first, upper: newValue.second) }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.2))
            part(viewport.lower, viewport.upper).foregroundStyle(.white.opacity(0.6))
            part(start, end).foregroundStyle(.yellow)
        }
        .frame(width: width, height: Self.height)
        .accessibilityHidden(true)
    }

    private func part(_ lower: Double, _ upper: Double) -> some View {
        let whole = TimelineViewport.whole(duration)
        let left = min(max(0, whole.x(of: lower, width: width)), max(0, width - Self.height))
        let right = min(max(left + Self.height, whole.x(of: upper, width: width)), max(Self.height, width))
        return Capsule().frame(width: right - left).offset(x: left)
    }
}
