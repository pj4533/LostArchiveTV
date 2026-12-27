//
//  PlayerLayout.swift
//  LostArchiveTV
//

import SwiftUI

/// Where things go in the full-screen player.
///
/// An upright phone has the video in the middle, with the details below it. On its side there is no room for that, so
/// the details and the buttons move to a panel on the right, and the video gets the rest of the screen.
enum PlayerLayout {
    /// The panel with the details and the buttons.
    static let panelWidth: CGFloat = 232
    /// The column of buttons in it.
    static let buttonColumnWidth: CGFloat = 56
    /// Room for the back button, which would cover the controls of the video.
    static let backButtonWidth: CGFloat = 60

    static func isWide(_ verticalSizeClass: UserInterfaceSizeClass?) -> Bool { verticalSizeClass == .compact }

    /// The place of the video on a page.
    static func videoFrame(in size: CGSize, isWide: Bool, hasBackButton: Bool) -> CGRect {
        if isWide {
            let left = hasBackButton ? backButtonWidth : 0
            return CGRect(x: left, y: 0, width: max(0, size.width - panelWidth - left), height: size.height)
        }
        // Below the settings button, and above the title and the buttons
        let area = CGRect(x: 0, y: 70, width: size.width, height: max(0, size.height - 70 - 210))
        let side = min(area.width, area.height)
        return CGRect(x: area.midX - side / 2, y: area.midY - side / 2, width: side, height: side)
    }

    /// The most that the details below the video may take of an upright page, so that they do not cover the picture.
    /// Nearly all videos are 4:3 or wider.
    static func detailsHeight(in size: CGSize) -> CGFloat {
        let video = videoFrame(in: size, isWide: false, hasBackButton: false)
        return max(0, size.height - (video.midY + video.width * 3 / 8))
    }
}

/// How much is told about a video. Large letters leave no room for everything.
enum VideoDetails: Int, CaseIterable, Comparable {
    case title, time, collection, file, oneLine, twoLines, all

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// Lines of the description.
    var descriptionLines: Int { max(0, rawValue - Self.file.rawValue) }
}

/// Puts the video in its place. One layout for both orientations, so that the player stays as it is when the phone turns.
struct VideoPlacement: Layout {
    let isWide: Bool
    let hasBackButton: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frame = PlayerLayout.videoFrame(in: bounds.size, isWide: isWide, hasBackButton: hasBackButton)
            .offsetBy(dx: bounds.minX, dy: bounds.minY)
        for subview in subviews {
            subview.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
        }
    }
}
