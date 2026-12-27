//
//  TrimInfoRow.swift
//  LostArchiveTV
//

import SwiftUI

/// Start, length and end of the clip, as exact as the zoom.
struct TrimInfoRow: View {
    let timeline: TrimTimeline

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(centre: "\(length) selected")
            row(centre: length)
            row(centre: nil)
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.white)
        .lineLimit(1)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        // Digits that fade into each other while the strip zooms cannot be read
        .transaction { $0.animation = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Clip length")
        .accessibilityValue(TrimTimeFormat.words(timeline.end - timeline.start))
        .accessibilityIdentifier("trim.length")
    }

    private var length: String {
        let seconds = timeline.end - timeline.start
        return TrimTimeFormat.string(seconds, step: timeline.step, hours: seconds >= 3600)
    }

    /// While the playhead is moved, its time is what matters.
    private func row(centre: String?) -> some View {
        HStack(spacing: 8) {
            Text(time(timeline.start))
                .foregroundStyle(timeline.dragged == .start ? .yellow : .white)
            Spacer(minLength: 0)
            Text(time(timeline.end))
                .foregroundStyle(timeline.dragged == .end ? .yellow : .white)
        }
        .overlay {
            if timeline.dragged == .playhead { Text(time(timeline.playhead)).fontWeight(.semibold) } else if let centre { Text(centre) }
        }
        // As wide as the three beside each other, for the choice above
        .background {
            HStack(spacing: 8) {
                ForEach([time(timeline.start), centre ?? "", time(timeline.start)], id: \.self) { Text($0).fixedSize() }
            }
            .hidden()
        }
    }

    private func time(_ seconds: Double) -> String {
        TrimTimeFormat.string(seconds, step: timeline.step, hours: timeline.duration >= 3600)
    }
}
