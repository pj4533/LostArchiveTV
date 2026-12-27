import Testing
import UIKit
@testable import LATV

struct ScreenCornersTests {
    @Test(arguments: [
        (UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0), false, CGFloat(0)),      // home button
        (UIEdgeInsets(top: 44, left: 0, bottom: 34, right: 0), false, CGFloat(40)),    // first notch phones
        (UIEdgeInsets(top: 47, left: 0, bottom: 34, right: 0), false, CGFloat(47)),    // later notch phones
        (UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0), false, CGFloat(55)),    // Dynamic Island
        (UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0), false, CGFloat(62)),    // thin borders
        (UIEdgeInsets(top: 0, left: 62, bottom: 20, right: 62), false, CGFloat(62)),   // the same on its side
        (UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0), true, CGFloat(18))      // iPad without home button
    ])
    func radius_followsTheShapeOfTheDevice(insets: UIEdgeInsets, isPad: Bool, expected: CGFloat) {
        #expect(ScreenCorners.estimate(insets: insets, isPad: isPad) == expected)
    }
}
