//
//  PictureFitTests.swift
//  LostArchiveTVTests
//

import CoreGraphics
import Testing
@testable import LATV

/// Issue #216: a wide film whose file has black bars had black on all four sides of a phone on its side.
struct PictureFitTests {
    private static let sideways = CGRect(x: 0, y: 0, width: 874, height: 402), upright = CGRect(x: 0, y: 93, width: 402, height: 402)

    struct Case: Sendable {
        let name: String
        let crop: PictureCrop?
        let area: CGRect
        /// Of the player's view. Nil when it stays as large as its place.
        let size: CGSize?
    }

    private static let letterbox = PictureCrop(aspect: 16 / 9, x: 0, y: 48 / 360), pillarbox = PictureCrop(aspect: 854 / 480, x: 105 / 854, y: 0)
    static let cases = [
        Case(name: "BlackWidow1954 on its side", crop: letterbox, area: sideways, size: CGSize(width: 874, height: 402)),
        Case(name: "upright", crop: letterbox, area: upright, size: nil),
        Case(name: "4:3 in 16:9, upright", crop: pillarbox, area: upright, size: CGSize(width: 402, height: 299.6)),
        Case(name: "4:3 in 16:9, on its side", crop: pillarbox, area: sideways, size: nil),
        Case(name: "wide in 4:3", crop: PictureCrop(aspect: 4 / 3, x: 0, y: 59 / 480), area: sideways, size: CGSize(width: 710.7, height: 402)),
        Case(name: "wide in 4:3, on an iPad", crop: PictureCrop(aspect: 4 / 3, x: 0, y: 59 / 480), area: CGRect(x: 0, y: 0, width: 1024, height: 700),
             size: CGSize(width: 1024, height: 700)),
        Case(name: "all sides", crop: PictureCrop(aspect: 854 / 480, x: 77 / 854, y: 90 / 480), area: sideways, size: CGSize(width: 874, height: 402)),
        Case(name: "upright video", crop: PictureCrop(aspect: 9 / 16, x: 0, y: 0.15), area: upright, size: CGSize(width: 323, height: 402)),
        Case(name: "upright video in 16:9, upright", crop: PictureCrop(aspect: 16 / 9, x: 217 / 640, y: 0), area: upright, size: CGSize(width: 402, height: 402)),
        Case(name: "nothing known", crop: nil, area: sideways, size: nil),
    ]

    @Test(arguments: cases)
    func theView_isWhereTheDesignSays(_ item: Case) {
        let place = PictureFit.place(item.crop, in: item.area)
        #expect(place.fills == (item.size != nil), "\(item.name)")
        guard let size = item.size else { return #expect(place.frame == item.area, "\(item.name)") }
        #expect(abs(place.frame.width - size.width) < 0.5 && abs(place.frame.height - size.height) < 0.5, "\(item.name): \(place.frame)")
        #expect(abs(place.frame.midX - item.area.midX) < 0.01 && abs(place.frame.midY - item.area.midY) < 0.01)
    }

    /// The one that the owner saw: both ends of the screen, and nothing lost.
    @Test
    func aWidePicture_reachesBothEndsOfTheScreen() {
        let place = PictureFit.place(Self.letterbox, in: Self.sideways)
        let picture = Self.picture(of: Self.letterbox, in: place)
        #expect(place.fills && picture.minX == 0 && picture.maxX == 874)
        #expect(picture.minY >= 0 && picture.maxY <= 402)
    }

    /// Bars on all four sides in a 16:9 file. The view is wider than the screen then, where nothing of the system is in it.
    @Test
    func aPictureWithBarsOnAllSides_reachesTwoEdges() {
        for (crop, width) in [(PictureCrop(aspect: 16 / 9, x: 80 / 640, y: 45 / 360), 402 * 16.0 / 9), (PictureCrop(aspect: 16 / 9, x: 80 / 640, y: 53 / 360), 402 * 480.0 / 254)] {
            let place = PictureFit.place(crop, in: Self.sideways, mayStickOut: true), picture = Self.picture(of: crop, in: place)
            #expect(abs(picture.height - 402) < 0.1 && abs(picture.width - width) < 0.1 && Self.sideways.insetBy(dx: -0.01, dy: -0.01).contains(picture), "\(picture)")
            #expect(place.fills && place.frame.width > 874 && place.frame.height == 402)
            #expect(PictureFit.place(crop, in: Self.sideways).frame.width <= 874, "not with the system's controls")
        }
    }

    /// Where the picture lies on the screen, with the parts that the view cuts off.
    private static func picture(of crop: PictureCrop, in place: (frame: CGRect, fills: Bool)) -> CGRect {
        let frame = place.frame, whole = min(frame.width, frame.height * crop.aspect), filled = max(frame.width, frame.height * crop.aspect)
        let width = place.fills ? filled : whole, height = width / crop.aspect
        return CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height)
            .insetBy(dx: width * crop.x, dy: height * crop.y)
    }

    @Test
    func anyBarsInAnyPlace_nothingIsCutAndNothingIsSmaller() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<5000 {
            let crop = PictureCrop(aspect: .random(in: 0.4...2.8, using: &random), x: Bool.random() ? 0 : .random(in: 0...0.3, using: &random),
                                   y: Bool.random() ? 0 : .random(in: 0...0.3, using: &random))
            let area = CGRect(x: .random(in: -50...50, using: &random), y: 20, width: .random(in: 50...1400, using: &random), height: .random(in: 50...1400, using: &random))
            let mayStickOut = Bool.random()
            let place = PictureFit.place(crop, in: area, mayStickOut: mayStickOut), picture = Self.picture(of: crop, in: place)
            #expect(place.frame.minY > area.minY - 0.01 && place.frame.maxY < area.maxY + 0.01, "\(crop) \(area)")
            #expect(area.insetBy(dx: -0.01, dy: -0.01).contains(mayStickOut ? picture : place.frame), "\(crop) \(area)")
            #expect(place.frame.insetBy(dx: -0.01, dy: -0.01).contains(picture), "\(crop) \(area) loses a part")
            #expect(picture.width >= Self.picture(of: crop, in: (area, false)).width - 0.01, "\(crop) \(area) is smaller")
        }
    }

    @Test
    func aPlaceWithoutSize_isNoProblem() {
        #expect(PictureFit.place(Self.letterbox, in: .zero).fills == false)
    }

    // MARK: - When the size may change

    private static let old = ShownCrop(file: "a.mp4", area: sideways.size, crop: nil), new = ShownCrop(file: "a.mp4", area: sideways.size, crop: letterbox)

    @Test
    func whileSomebodyWatches_theSizeStays() {
        #expect(Self.old.next(Self.new, isCurrent: true, areStill: true, showsFilm: true) == Self.old)
        // A swipe shows two pages
        #expect(Self.old.next(Self.new, isCurrent: false, areStill: false, showsFilm: true) == Self.old)
        #expect(Self.old.next(Self.new, isCurrent: false, areStill: false, showsFilm: false) == Self.old)
    }

    /// Then the app knows that it cuts off a part of the picture.
    @Test
    func aCropThatWasWrong_endsAlsoWhileSomebodyWatches() {
        func shown(_ x: Double, _ y: Double) -> ShownCrop {
            ShownCrop(file: "a.mp4", area: Self.sideways.size, crop: PictureCrop(aspect: 16 / 9, x: x, y: y))
        }
        #expect(Self.new.next(Self.old, isCurrent: true, areStill: true, showsFilm: true) == Self.old)
        #expect(shown(0, 0.13).next(shown(0, 0.1), isCurrent: true, areStill: true, showsFilm: true) == shown(0, 0.1))
        #expect(shown(0.1, 0.1).next(shown(0.2, 0.05), isCurrent: true, areStill: true, showsFilm: true) == shown(0.1, 0.05), "nothing grows")
        #expect(shown(0.1, 0).next(shown(0, 0.1), isCurrent: true, areStill: true, showsFilm: true) == Self.old)
        // Two pages are on screen, and at rest in a moment
        #expect(Self.new.next(Self.old, isCurrent: true, areStill: false, showsFilm: true) == Self.new)
    }

    @Test
    func whenNobodyCanSeeIt_theSizeChanges() {
        #expect(Self.old.next(Self.new, isCurrent: false, areStill: true, showsFilm: true) == Self.new)
        #expect(Self.old.next(Self.new, isCurrent: true, areStill: true, showsFilm: false) == Self.new, "nothing of the film is there yet")
        var turned = Self.new
        turned.area = Self.upright.size
        #expect(Self.old.next(turned, isCurrent: true, areStill: true, showsFilm: true) == turned)
        // The bars of one copy say nothing about another
        let other = ShownCrop(file: "b.mp4", area: Self.sideways.size, crop: nil)
        #expect(Self.new.next(other, isCurrent: true, areStill: false, showsFilm: true) == other)
    }
}
