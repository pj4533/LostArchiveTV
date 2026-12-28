//
//  PlayerLayout.swift
//  LostArchiveTV
//

import SwiftUI

/// Where things go in the full-screen player.
///
/// An upright phone has the video in the middle, with the details below it. In a wide window, such as that of a phone on its side
/// or of an iPad, the video has the whole window, and the details, the buttons and the player's controls lie on top of it. A tap
/// hides them, see `PlayerUIState`, and the video stays where it is.
enum PlayerLayout {
    /// The column of buttons on the right.
    static let buttonColumnWidth: CGFloat = 56
    /// Room for the back button, left of the details.
    static let backButtonWidth: CGFloat = 60
    /// Between the UI and the edge at the top, and between its parts.
    static let gap: CGFloat = 8
    /// Between the UI and what the system has at the bottom.
    static let bottomGap: CGFloat = 4

    /// The row of controls needs this width, so that the time line is long enough to be used.
    static let roomySide: CGFloat = 520

    static func shape(of window: CGSize) -> PlayerShape {
        guard window.width > window.height || window.width >= roomySide else { return .upright }
        if min(window.width, window.height) < roomySide { return .low }
        return window.width > window.height ? .broad : .tall
    }

    /// How far down the buttons reach that close or resize an iPad window. No safe area tells of them.
    /// - Parameter corner: what the system takes of the corner. It is as wide as high when only its rounding does.
    static func windowButtons(_ corner: CGSize) -> CGFloat { corner.width == corner.height ? 0 : corner.height }

    /// The place of the video on a page.
    /// - Parameter sideMargin: see `PlayerInsets`. Only for a wide page, which is as large as the window.
    static func videoFrame(in size: CGSize, isWide: Bool, sideMargin: CGFloat = 0) -> CGRect {
        if isWide {
            return CGRect(x: sideMargin, y: 0, width: max(0, size.width - 2 * sideMargin), height: size.height)
        }
        // Below the settings button, and above the title and the buttons
        if let low = lowUprightFrame(in: size) { return low }
        let area = CGRect(x: 0, y: 70, width: size.width, height: max(0, size.height - 70 - 210))
        let side = min(area.width, area.height)
        return CGRect(x: area.midX - side / 2, y: area.midY - side / 2, width: side, height: side)
    }

    /// How far the time line of the system stays above the lower edge of an upright page's video. The tab bar's height keeps it off the
    /// buttons beside the video. Without a tab bar the buttons are lower, but not by as much, and the heart lay on the menu.
    static func systemControlsInset(in size: CGSize, bottom: CGFloat) -> CGFloat {
        let video = videoFrame(in: size, isWide: false)
        // Six buttons with their gaps. The time line keeps a little distance from its edge by itself.
        let needed = video.maxY - (size.height - 6 * 44 - 5 * 12) - 9
        // On the lowest screens it would lie on the play button instead
        return needed <= video.height / 2 - 80 ? max(bottom, needed) : bottom
    }

    /// In the smallest windows of an iPad, hardly anything would be left between the UI above and below the video. There the video
    /// is beside the buttons, and only the title and the hint are certain to have a place below it. No phone is that low.
    private static func lowUprightFrame(in size: CGSize) -> CGRect? {
        let width = size.width - buttonColumnWidth
        guard width > 0, min(size.width, size.height - 70 - 210) < width * 3 / 4 else { return nil }
        // From the bottom, because a list's player has its back button at the top
        let end = size.height - 125, height = min(width * 3 / 4, end - 44)
        return height > 0 ? CGRect(x: 0, y: end - height, width: width, height: height) : nil
    }

    /// The most that the details below the video may take of an upright page, so that they do not cover the picture.
    /// Nearly all videos are 4:3 or wider.
    static func detailsHeight(in size: CGSize) -> CGFloat {
        let video = videoFrame(in: size, isWide: false)
        return max(0, size.height - (video.midY + min(video.height, video.width * 3 / 4) / 2))
    }

    /// The places of the UI on a wide page. They have nothing in common, whatever the window.
    /// - Parameter isBesideStatus: whether a text stands in the middle of the picture, see `SlotStatusView`.
    static func wide(in size: CGSize, insets: PlayerInsets, hasBackButton: Bool,
                     isBesideStatus: Bool = false) -> (details: CGRect, buttons: CGRect, controls: CGRect) {
        let top = insets.top + gap, bottom = size.height - insets.bottom - bottomGap
        let buttons = CGRect(x: size.width - insets.trailing - buttonColumnWidth, y: top,
                             width: buttonColumnWidth, height: max(0, bottom - top))
        let left = insets.leading + 12
        let controls = CGRect(x: left, y: bottom - 44, width: max(0, buttons.minX - gap - left), height: 44)
        // The text in the middle is about 90 points high
        let status = size.height / 2 - 48 ... size.height / 2 + 48
        if shape(of: size).isRoomy {
            // At the bottom, where an upright iPad has a free band below the picture
            let x = left + 8, end = controls.minY - gap
            let y = max(min(end - 200, pictureEnd(in: size) + gap), isBesideStatus ? status.upperBound : top)
            let details = CGRect(x: x, y: y, width: max(0, min(480, buttons.minX - gap - x)), height: max(0, end - y))
            return (details, buttons, controls)
        }
        let end = isBesideStatus ? min(controls.minY, status.lowerBound) : controls.minY
        let details = CGRect(x: left + (hasBackButton ? backButtonWidth : 0), y: top,
                             width: min(320, size.width * 0.4), height: max(0, end - gap - top))
        return (details, buttons, controls)
    }

    /// The lower edge of a 4:3 picture that is as wide as the page.
    private static func pictureEnd(in size: CGSize) -> CGFloat { size.height / 2 + size.width * 3 / 8 }

    /// Whether the UI lies on a 4:3 picture. On an upright iPad, the details and the buttons of the video fit below it.
    static func coversThePicture(in size: CGSize, insets: PlayerInsets) -> Bool {
        guard shape(of: size) == .tall else { return true }
        return size.height - insets.bottom - bottomGap - 6 * 44 < pictureEnd(in: size) - gap
    }
}

/// How the player is laid out. The size of the window decides it, and nothing else: an iPad can give it any size.
enum PlayerShape {
    /// The video in the middle, with the UI around it. Every upright phone, and narrow windows.
    case upright
    /// Wide, but not high. Every phone on its side.
    case low
    /// An iPad on its side.
    case broad
    /// An upright iPad, or half of one on its side.
    case tall

    /// The video has the whole window, and the UI lies on top of it.
    var isWide: Bool { self != .upright }
    /// There is room for larger texts.
    var isRoomy: Bool { self == .broad || self == .tall }
}

extension EnvironmentValues {
    /// Set by `SwipeablePlayerView`, for everything in the player.
    @Entry var playerShape = PlayerShape.upright
}

/// What the UI of a wide page keeps clear of at the edges of the window: the camera, the tab bar and the home indicator.
struct PlayerInsets: Equatable {
    var top: CGFloat = 0
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    var bottom: CGFloat = 0
    /// See `PlayerLayout.systemControlsInset`. Only for an upright page.
    var systemControls: CGFloat = 0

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

/// Puts the video in its place. One layout for every window, so that the player stays as it is when the device turns.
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
