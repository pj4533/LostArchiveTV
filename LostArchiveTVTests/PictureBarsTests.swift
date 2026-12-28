//
//  PictureBarsTests.swift
//  LostArchiveTVTests
//

import CoreGraphics
import Foundation
import Testing
@testable import LATV

/// How the black bars of a file are found and when they are believed. Issue #216.
struct PictureBarsTests {
    /// In lines of a file of 640 by 360: left, top, right, bottom.
    private func lines(_ picture: BarredPicture) throws -> [Int]? {
        let image = try picture.image(), pixels = try #require(PixelBlock(image))
        return PictureBars(pixels).map { bars in PictureBars.Edge.allCases.map { Int((bars[$0] / bars.grain($0)).rounded()) } }
    }

    // MARK: - One picture

    @Test
    func bars_areMeasured() throws {
        #expect(try lines(.letterbox) == [0, 53, 0, 53])
        #expect(try lines(.whole) == [0, 0, 0, 0])
        #expect(try lines(.whole.with { $0.picture = CGRect(x: 80, y: 0, width: 480, height: 360) }) == [80, 0, 80, 0])
        #expect(try lines(.whole.with { $0.picture = CGRect(x: 40, y: 50, width: 560, height: 262) }) == [40, 50, 40, 48])
        #expect(try lines(.letterbox.with { $0.noise = 6 }) == [0, 53, 0, 53], "the noise of an old tape")
    }

    @Test
    func whatIsNotBlack_isNoBar() throws {
        #expect(try lines(.letterbox.with { $0.bars = 30 }) == [0, 0, 0, 0])
        #expect(try lines(.letterbox.with { $0.marks = [BarredPicture.text] }) == [0, 53, 0, 22], "the text stays")
        #expect(try lines(.letterbox.with { $0.light = 0 }) == nil, "all black says nothing")
    }

    /// The dark is part of the picture there.
    @Test
    func aTitleOrADarkScene_isNoWitness() throws {
        func witnesses(_ picture: BarredPicture) throws -> [Bool] {
            let image = try picture.image(), pixels = try #require(PixelBlock(image))
            return try #require(PictureBars(pixels)).witnesses
        }
        #expect(try witnesses(.letterbox) == [true, true, true, true])
        let title = try witnesses(.letterbox.with { $0.light = 0; $0.marks = [CGRect(x: 200, y: 150, width: 6, height: 40), CGRect(x: 300, y: 160, width: 6, height: 40)] })
        #expect(title[1] == false && title[3] == false)
        // A lamp in the dark
        let lamp = try witnesses(.letterbox.with { $0.light = 0; $0.marks = [CGRect(x: 0, y: 60, width: 100, height: 200), CGRect(x: 90, y: 100, width: 550, height: 8)] })
        #expect(lamp[1] == false && lamp[3] == false)
    }

    /// What the app keeps of a picture is smaller, and a JPEG.
    @Test
    func theKeptPicture_hasTheSameBars() throws {
        let large = BarredPicture(file: CGSize(width: 1920, height: 1080), picture: CGRect(x: 0, y: 140, width: 1920, height: 800))
        let kept = try #require(VideoPicture.data(from: try large.image(), shownAs: large.file))
        let found = try #require(PictureBars.decoded(kept)), bars = try #require(found.bars)
        #expect(abs(bars[.top] - 140.0 / 1080) <= bars.grain(.top) && abs(bars[.bottom] - 140.0 / 1080) <= bars.grain(.bottom))
        #expect(abs(found.aspect - 16.0 / 9) < 0.01 && bars.isWitness(.top) && bars.isWitness(.bottom))
    }

    @Test
    func smallPictures_ofBothKinds_agree() throws {
        for picture in [BarredPicture.letterbox, .whole.with { $0.picture = CGRect(x: 80, y: 0, width: 480, height: 360) }] {
            let squeezed = try #require(PictureBars.small(try picture.small(), ofShape: 16 / 9))
            let padded = try #require(PictureBars.small(try picture.small(keepsShape: true), ofShape: 16 / 9))
            for edge in PictureBars.Edge.allCases {
                #expect(abs(squeezed[edge] - padded[edge]) <= 1.5 * padded.grain(edge), "\(edge): \(squeezed.bars) \(padded.bars)")
                #expect(squeezed.isWitness(edge) && padded.isWitness(edge))
            }
        }
    }

    // MARK: - The proof

    private func evidence(_ decoded: [BarredPicture], _ small: [BarredPicture]) throws -> PictureEvidence {
        var evidence = PictureEvidence()
        for picture in decoded {
            let found = try #require(PictureBars.decoded(try picture.jpeg()))
            evidence.add(decoded: found.bars, aspect: found.aspect)
        }
        for picture in small { if let bars = PictureBars.small(try picture.small(), ofShape: 16 / 9) { evidence.add(small: bars) } }
        return evidence
    }

    private func three(_ picture: BarredPicture) -> [BarredPicture] { [picture, picture, picture] }

    @Test
    func theSameBarsEverywhere_areCut() throws {
        let crop = try #require(try evidence([.letterbox], three(.letterbox)).crop)
        #expect(crop.x == 0 && abs(crop.y - 51.0 / 360) < 1.01 / 360, "two lines stay")
        let sides = BarredPicture.whole.with { $0.picture = CGRect(x: 80, y: 0, width: 480, height: 360) }
        let other = try #require(try evidence([sides], three(sides)).crop)
        #expect(other.y == 0 && abs(other.x - 78.0 / 640) < 1.01 / 640)
    }

    @Test
    func anyDoubt_showsTheWholeFile() throws {
        let title = BarredPicture.letterbox.with { $0.light = 0; $0.marks = [CGRect(x: 200, y: 150, width: 6, height: 40), CGRect(x: 300, y: 160, width: 6, height: 40)] }
        let black = BarredPicture.letterbox.with { $0.light = 0 }
        let uneven = BarredPicture.letterbox.with { $0.picture = CGRect(x: 0, y: 40, width: 640, height: 260) }
        let thin = BarredPicture.letterbox.with { $0.picture = CGRect(x: 0, y: 6, width: 640, height: 348) }
        let tiny = BarredPicture.letterbox.with { $0.picture = CGRect(x: 0, y: 130, width: 640, height: 100) }
        #expect(try evidence([], three(.letterbox)).crop == nil, "nothing of the file itself")
        #expect(try evidence([.letterbox], []).crop == nil)
        #expect(try evidence([.letterbox], [.letterbox, .letterbox]).crop == nil, "two are no proof")
        #expect(try evidence([.letterbox], [.letterbox, .letterbox, black, title]).crop == nil, "neither are a black one and a title")
        #expect(try evidence([title], three(.letterbox)).crop == nil)
        #expect(try evidence([.letterbox], three(.whole)).crop == nil)
        #expect(try evidence([.letterbox], three(.letterbox) + [.whole]).crop == nil, "one scene has another shape")
        for odd in [uneven, thin, tiny, .whole, black] {
            let found = try evidence([odd], three(odd))
            #expect(found.crop == nil && !found.showsBars, "\(odd.picture)")
        }
    }

    @Test
    func aDarkFilm_isFoundByItsLitScenes() throws {
        let black = BarredPicture.letterbox.with { $0.light = 0 }
        #expect(try evidence([black, .letterbox], [black, .letterbox, .letterbox, .letterbox, black]).crop != nil)
    }

    /// Later pictures can only show more.
    @Test
    func somethingInTheBar_isNeverCutAgain() throws {
        let higher = BarredPicture.letterbox.with { $0.picture = CGRect(x: 0, y: 40, width: 640, height: 280) }
        let text = BarredPicture.letterbox.with { $0.marks = [BarredPicture.text] }
        #expect(try evidence([.letterbox, text], three(.letterbox)).crop == nil)
        #expect(try evidence([.letterbox], three(.letterbox) + [text]).crop == nil)
        #expect(try (evidence([.letterbox, higher], three(.letterbox)).crop?.y ?? 0) <= 40.0 / 360)

        // Also when many pictures have come since
        let others = (0..<12).map { step in BarredPicture.letterbox.with { $0.picture = CGRect(x: 0, y: 53, width: 640 - 2 * step, height: 254) } }
        #expect(try evidence([text] + others, three(.letterbox)).crop == nil)
    }
}
