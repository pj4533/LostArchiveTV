//
//  PlayerLayout.swift
//  LostArchiveTV
//

import SwiftUI

/// Where things go in the full-screen player.
///
/// An upright phone has the video in the middle, with the details below it. On its side the video has the whole screen, and
/// the details, the buttons and the player's controls lie on top of it. A tap hides them, see `PlayerUIState`, and the video
/// stays where it is.
enum PlayerLayout {
    /// The column of buttons on the right.
    static let buttonColumnWidth: CGFloat = 56
    /// Room for the back button, left of the details.
    static let backButtonWidth: CGFloat = 60
    /// Between the UI and the edge at the top, and between its parts.
    static let gap: CGFloat = 8
    /// Between the UI and what the system has at the bottom.
    static let bottomGap: CGFloat = 4

    static func isWide(_ verticalSizeClass: UserInterfaceSizeClass?) -> Bool { verticalSizeClass == .compact }

    /// The place of the video on a page.
    /// - Parameter sideMargin: see `PlayerInsets`. Only for a wide page, which is as large as the screen.
    static func videoFrame(in size: CGSize, isWide: Bool, sideMargin: CGFloat = 0) -> CGRect {
        if isWide {
            return CGRect(x: sideMargin, y: 0, width: max(0, size.width - 2 * sideMargin), height: size.height)
        }
        // Below the settings button, and above the title and the buttons
        let area = CGRect(x: 0, y: 70, width: size.width, height: max(0, size.height - 70 - 210))
        let side = min(area.width, area.height)
        return CGRect(x: area.midX - side / 2, y: area.midY - side / 2, width: side, height: side)
    }

    /// The most that the details below the video may take of an upright page, so that they do not cover the picture.
    /// Nearly all videos are 4:3 or wider.
    static func detailsHeight(in size: CGSize) -> CGFloat {
        let video = videoFrame(in: size, isWide: false)
        return max(0, size.height - (video.midY + video.width * 3 / 8))
    }

    /// The places of the UI on a wide page. They have nothing in common, whatever the phone.
    /// - Parameter isBesideStatus: whether a text stands in the middle of the picture, see `SlotStatusView`.
    static func wide(in size: CGSize, insets: PlayerInsets, hasBackButton: Bool,
                     isBesideStatus: Bool = false) -> (details: CGRect, buttons: CGRect, controls: CGRect) {
        let bottom = size.height - insets.bottom - bottomGap
        let buttons = CGRect(x: size.width - insets.trailing - buttonColumnWidth, y: gap,
                             width: buttonColumnWidth, height: max(0, bottom - gap))
        let left = insets.leading + 12
        let controls = CGRect(x: left, y: bottom - 44, width: max(0, buttons.minX - gap - left), height: 44)
        // The text in the middle is about 90 points high
        let end = isBesideStatus ? min(controls.minY, size.height / 2 - 48) : controls.minY
        let details = CGRect(x: left + (hasBackButton ? backButtonWidth : 0), y: gap,
                             width: min(320, size.width * 0.4), height: max(0, end - 2 * gap))
        return (details, buttons, controls)
    }
}

/// What the UI of a wide page keeps clear of at the edges of the screen: the camera, the tab bar and the home indicator.
struct PlayerInsets: Equatable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    var bottom: CGFloat = 0

    /// The same on both sides, so that a text in the middle of the video is in the middle of the screen, whichever way the
    /// phone lies. The video itself has the whole screen: the camera covers a little of films wider than 1.86 to 1.
    var sideMargin: CGFloat { max(leading, trailing) }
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
    let sideMargin: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frame = PlayerLayout.videoFrame(in: bounds.size, isWide: isWide, sideMargin: sideMargin)
            .offsetBy(dx: bounds.minX, dy: bounds.minY)
        for subview in subviews {
            subview.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
        }
    }
}
