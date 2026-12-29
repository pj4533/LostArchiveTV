//
//  PlayerHost.swift
//  LostArchiveTV
//

import AVKit
import UIKit

/// Holds the system player and gives it the safe area that its controls are laid out in.
///
/// UIKit works out the safe area of a view when the view is laid out, and the pages of a feed are moved without that. So the
/// player kept the area of the place where its page was laid out last: the height of the tab bar at the bottom when that was below
/// the screen, nothing for the first video, the status bar at the top after its page had been above the screen. The time line of
/// the first video, and of every one gone back to, lay on the buttons beside the video. In a view that is lower than its place
/// the time line was too high and touched the play button.
///
/// A view controller can add to the safe area of its child but cannot take from it: UIKit ignores what is below zero. So this
/// view reaches further up and down than the player, by more than the status bar or the tab bar take. UIKit then finds nothing
/// that covers the player, wherever the page is, and what is added here is all there is.
final class PlayerHost: UIViewController {
    let player = AVPlayerViewController()
    /// How far the player is from the upper and from the lower edge of this view.
    var margin: CGFloat = 0 {
        didSet {
            guard margin != oldValue else { return }
            viewIfLoaded?.setNeedsLayout()
            apply()
        }
    }
    /// What the controls of the player keep clear of at the edges of its view.
    var keepsClear = UIEdgeInsets.zero {
        didSet { if keepsClear != oldValue { apply() } }
    }

    /// The next layout is one that the video follows at once.
    private var isResizing = false

    /// Call when the player gets another size while somebody watches. It has that at once, and is drawn as large as it was at first. The
    /// system does the rest: nothing is laid out again on the way, and the main thread has nothing to do for it.
    /// - Parameters:
    ///   - size: how large the video was, as a part of its size now. 1 when nobody is to see it grow.
    ///   - gravity: how the video lies in its new frame, which it gets with the next layout.
    func resize(from size: CGFloat, _ gravity: AVLayerVideoGravity) {
        Self.atOnce { player.videoGravity = gravity }
        isResizing = true
        viewIfLoaded?.setNeedsLayout()
        player.view.layer.removeAnimation(forKey: "growth")
        guard size < 1 else { return }
        let growth = CABasicAnimation(keyPath: "transform.scale")
        growth.fromValue = size
        growth.toValue = 1
        growth.duration = 0.35
        growth.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Or a frame that is drawn before it begins shows the new size
        growth.fillMode = .backwards
        player.view.layer.add(growth, forKey: "growth")
    }

    /// AVFoundation moves the video to a new gravity or size in 0.25 s by itself. Together with the growth, the video would become
    /// smaller first.
    private static func atOnce(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    /// Only the player takes touches.
    private final class Margins: UIView {
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            subviews.contains { $0.frame.contains(point) }
        }
    }

    override func loadView() { view = Margins() }

    // The screen is as the player wants it, as if nothing stood between: it hides the status bar
    override var childForStatusBarHidden: UIViewController? { player }
    override var childForStatusBarStyle: UIViewController? { player }
    override var childForHomeIndicatorAutoHidden: UIViewController? { player }
    override var childForScreenEdgesDeferringSystemGestures: UIViewController? { player }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(player)
        view.addSubview(player.view)
        player.didMove(toParent: self)
        apply()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let frame = CGRect(x: 0, y: margin, width: view.bounds.width, height: max(0, view.bounds.height - 2 * margin))
        if player.view.frame != frame { player.view.frame = frame }
        guard isResizing else { return }
        isResizing = false
        Self.atOnce {
            player.view.setNeedsLayout()
            player.view.layoutIfNeeded()
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        apply()
    }

    private func apply() {
        guard isViewLoaded else { return }
        // What still reaches the player: at the sides, and where something takes more than the margin
        let own = view.safeAreaInsets
        let more = UIEdgeInsets(top: max(0, keepsClear.top - max(0, own.top - margin)), left: max(0, keepsClear.left - own.left),
                                bottom: max(0, keepsClear.bottom - max(0, own.bottom - margin)), right: max(0, keepsClear.right - own.right))
        if player.additionalSafeAreaInsets != more { player.additionalSafeAreaInsets = more }
    }
}
