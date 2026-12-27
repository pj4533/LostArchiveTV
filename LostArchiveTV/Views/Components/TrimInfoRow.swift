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
            // While the playhead is moved, its time is what matters.
            if timeline.dragged == .playhead {
                row { Text(time(timeline.playhead)).fontWeight(.semibold) }
            } else {
                row { Text("\(length) selected") }
                row { Text(length) }
            }
            row { EmptyView() }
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

    /// All three in one stack, so that it is as wide as they are and `ViewThatFits` can choose
    private func row(@ViewBuilder centre: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(time(timeline.start))
                .fixedSize()
                .foregroundStyle(timeline.dragged == .start ? .yellow : .white)
                .frame(maxWidth: .infinity, alignment: .leading)
            centre().fixedSize()
            Text(time(timeline.end))
                .fixedSize()
                .foregroundStyle(timeline.dragged == .end ? .yellow : .white)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func time(_ seconds: Double) -> String {
        TrimTimeFormat.string(seconds, step: timeline.step, hours: timeline.duration >= 3600)
    }
}
