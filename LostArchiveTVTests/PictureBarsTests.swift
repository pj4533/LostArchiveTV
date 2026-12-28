//
//  PictureBarsTests.swift
//  LostArchiveTVTests
//

import AVFoundation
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
        let tiny = BarredPicture.letterbox.with { $0.picture = CGRect(x: 0, y: 150, width: 640, height: 60) }
        #expect(try evidence([], three(.letterbox)).crop == nil, "nothing of the file itself")
        #expect(try evidence([.letterbox], []).crop == nil)
        #expect(try evidence([.letterbox], [.letterbox, .letterbox]).crop == nil, "two are no proof")
        #expect(try evidence([.letterbox], [.letterbox, .letterbox, black, title]).crop == nil, "neither are a black one and a title")
        #expect(try evidence([title], three(.letterbox)).crop == nil, "three are too few without a lit one of the file itself")
        #expect(try evidence([.letterbox], three(.whole)).crop == nil)
        #expect(try evidence([.letterbox], three(.letterbox) + [.whole]).crop == nil, "one scene has another shape")
        for odd in [uneven, thin, tiny, .whole, black] {
            #expect(try evidence([odd], three(odd) + three(odd)).crop == nil, "\(odd.picture)")
        }
        // A lit picture without bars ends the matter, and nothing more is loaded
        #expect(try !evidence([.whole], []).mayHaveBars && !evidence([thin], []).mayHaveBars)
        #expect(try evidence([.letterbox], []).mayHaveBars && !evidence([.letterbox], [.whole]).mayHaveBars)
    }

    @Test
    func aDarkFilm_isFoundByItsLitScenes() throws {
        let black = BarredPicture.letterbox.with { $0.light = 0 }
        #expect(try evidence([black, .letterbox], [black, .letterbox, .letterbox, .letterbox, black]).crop != nil)
    }

    /// The picture that the film starts with says nothing then, but the small ones do. Their lines are larger, and so is what stays.
    @Test
    func aBlackStart_isNoReasonForTheWholeFile() throws {
        let black = BarredPicture.letterbox.with { $0.light = 0 }
        let title = black.with { $0.marks = [CGRect(x: 200, y: 150, width: 6, height: 40), CGRect(x: 300, y: 160, width: 6, height: 40)] }
        for start in [black, title] {
            let crop = try #require(try evidence([start], three(.letterbox) + three(.letterbox)).crop)
            #expect(crop.x == 0 && crop.y <= 53.0 / 360 && crop.y > 44.0 / 360, "\(crop)")
            #expect(abs(crop.aspect - 16.0 / 9) < 0.01)
            #expect(try evidence([start], three(.letterbox) + three(.letterbox) + [.whole]).crop == nil)
        }
        // A bright mark in the bar of the file itself still counts
        #expect(try evidence([black.with { $0.marks = [BarredPicture.text] }], three(.letterbox) + three(.letterbox)).crop == nil)
    }

    /// A picture that is a little out of the middle, and an upright video in a wide file.
    @Test
    func unevenAndWideBars_areCutToo() throws {
        let uneven = BarredPicture.letterbox.with { $0.picture = CGRect(x: 0, y: 48, width: 640, height: 254) }
        #expect(abs(try #require(try evidence([uneven], three(uneven)).crop).y - 46.0 / 360) < 1.01 / 360, "the smaller bar, on both sides")
        let upright = BarredPicture.whole.with { $0.picture = CGRect(x: 219, y: 0, width: 202, height: 360) }
        let crop = try #require(try evidence([upright], three(upright)).crop)
        #expect(crop.y == 0 && crop.x <= 219.0 / 640 && crop.x > 215.0 / 640)
    }

    /// Issue #216: four lines more of the film, which a small picture shows as one of its own.
    @Test
    func aSceneThatIsALittleLarger_losesNothing() throws {
        let film = BarredPicture.letterbox.with { $0.picture = CGRect(x: 0, y: 50, width: 640, height: 260) }
        let scene = BarredPicture.letterbox.with { $0.picture = CGRect(x: 0, y: 46, width: 640, height: 268) }
        let crop = try evidence([film], three(film) + [scene]).crop
        #expect((crop?.y ?? 0) <= 46.0 / 360, "\(String(describing: crop))")
        #expect(abs(try #require(try evidence([film], three(film)).crop).y - 48.0 / 360) < 1.01 / 360, "the size of their lines alone costs nothing")
    }

    /// A film that plays gives its brightness as it was stored, where black is 16.
    @Test
    func aPlayedPicture_hasTheSameBars() async throws {
        let film = AVURLAsset(url: try await BarredPicture.letterbox.film()), reader = try AVAssetReader(asset: film)
        let track = try #require(try await film.loadTracks(withMediaType: .video).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        reader.add(output)
        #expect(reader.startReading())
        let buffer = try #require(output.copyNextSampleBuffer().flatMap { CMSampleBufferGetImageBuffer($0) })
        let bars = try #require(PixelBlock(buffer).flatMap { PictureBars($0) })
        #expect(abs(bars[.top] - 53.0 / 360) < 2.01 / 360 && abs(bars[.bottom] - 53.0 / 360) < 2.01 / 360 && bars[.left] == 0 && bars.isWitness(.top))
        #expect(!PictureCrop(aspect: 16 / 9, x: 0, y: 50.0 / 360).cuts(bars) && PictureCrop(aspect: 16 / 9, x: 0, y: 56.0 / 360).cuts(bars))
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
