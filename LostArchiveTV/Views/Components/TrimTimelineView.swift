//
//  TrimTimelineView.swift
//  LostArchiveTV
//

import SwiftUI

/// The strip with everything that belongs to it: fingers, VoiceOver and the line below.
struct TrimTimelineView: View {
    @ObservedObject var viewModel: VideoTrimViewModel
    /// How far beside the strip fingers still count, on each side
    let reach: CGFloat
    let link: TrimGestureLink

    private static let gap: CGFloat = 6

    var body: some View {
        let timeline = viewModel.timeline
        VStack(spacing: Self.gap) {
            TrimStrip(viewport: timeline.viewport, start: timeline.start, end: timeline.end, playhead: timeline.playhead,
                      duration: timeline.duration, dragged: timeline.dragged, width: timeline.width, pictures: viewModel.pictures)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewModel.setStripWidth($0 - 2 * TrimLayout.handleWidth) }
                .overlay { accessibleParts(timeline) }
                .overlay {
                    // Where fingers count
                    Color.clear
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                            link.strip = $0
                            link.filmStart = $0.minX + reach + TrimLayout.handleWidth
                        }
                        .padding(.horizontal, -reach)
                        .padding(.vertical, -14)
                        .accessibilityHidden(true)
                }
            TrimOverviewLine(viewport: timeline.viewport, start: timeline.start, end: timeline.end, duration: timeline.duration,
                             width: timeline.width)
                .opacity(timeline.isWhole ? 0 : 1)
                .animation(.easeInOut(duration: 0.2), value: timeline.isWhole)
        }
    }

    // MARK: - VoiceOver

    /// Lies over what is drawn and takes no touches. In the order in which they are read.
    private func accessibleParts(_ timeline: TrimTimeline) -> some View {
        let layout = timeline.layout
        let half = TrimLayout.handleWidth / 2
        return ZStack(alignment: .leading) {
            part(.start, "Start of clip", time: timeline.start, x: layout.start - half)
                .accessibilityIdentifier("trim.start")
                .accessibilitySortPriority(3)
            part(.playhead, "Playhead", time: timeline.playhead, x: min(max(0, layout.playhead ?? timeline.width / 2), timeline.width))
                .accessibilityIdentifier("trim.playhead")
                .accessibilitySortPriority(2)
            part(.end, "End of clip", time: timeline.end, x: layout.end + half)
                .accessibilityIdentifier("trim.end")
                .accessibilitySortPriority(1)
        }
        .frame(width: timeline.width, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trim.strip")
        .allowsHitTesting(false)
    }

    private func part(_ grip: TrimTimeline.Grip, _ name: LocalizedStringKey, time: Double, x: CGFloat) -> some View {
        Color.clear
            .frame(width: 24, height: TrimStrip.height)
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue(TrimTimeFormat.words(time))
            .accessibilityAdjustableAction { viewModel.move(grip, by: $0 == .increment ? 1 : -1) }
            .accessibilityActions {
                ForEach(Self.steps(grip, duration: viewModel.timeline.duration), id: \.seconds) { step in
                    Button("Earlier by \(step.name)") { viewModel.move(grip, by: -step.seconds) }
                    Button("Later by \(step.name)") { viewModel.move(grip, by: step.seconds) }
                }
                if grip != .playhead { Button("Move to Playhead") { viewModel.moveToPlayhead(grip) } }
            }
            .offset(x: x - 12)
    }

    private struct Step { let seconds: Double, name: String }

    /// Fine ones for the handles, long ones for the playhead: with "Move to Playhead" they lead to any place of a long video.
    private static func steps(_ grip: TrimTimeline.Grip, duration: Double) -> [Step] {
        let all = grip == .playhead
            ? [Step(seconds: 10, name: "10 seconds"), Step(seconds: 60, name: "1 minute"), Step(seconds: 600, name: "10 minutes")]
            : [Step(seconds: 0.1, name: "a tenth of a second"), Step(seconds: 10, name: "10 seconds")]
        return all.filter { $0.seconds < duration }
    }
}
