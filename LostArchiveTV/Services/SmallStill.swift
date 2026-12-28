//
//  SmallStill.swift
//  LostArchiveTV
//

import UIKit

/// The Archive's small pictures as stills of a film whose bars are cut off. They have to lie where the player's picture will.
@MainActor
enum SmallStill {
    /// By the picture that they were cut from. A page asks again whenever it is drawn.
    private static let films = {
        let films = NSCache<UIImage, UIImage>()
        films.countLimit = 20
        return films
    }()

    /// - Returns: the whole file and nothing else, but maybe in another shape, into which it was squeezed. Nil when that cannot be
    ///   told, for example of a poster.
    static func film(in picture: UIImage, ofShape aspect: Double) -> UIImage? {
        let size = picture.size
        guard size.width > 0, size.height > 0, aspect > 0 else { return nil }
        if abs(size.width / size.height / aspect - 1) <= 0.03 { return picture }
        // The picture of an item is one of these too, 180 wide
        guard let image = picture.cgImage, image.width <= 200, abs(size.width / size.height / (160 / 110) - 1) < 0.01 else { return nil }
        if let film = films.object(forKey: picture) { return film }
        var film = picture
        if let place = PixelBlock(image)?.padded(for: aspect),
           let inner = image.cropping(to: CGRect(x: place.columns.lowerBound, y: place.rows.lowerBound, width: place.columns.count, height: place.rows.count)) {
            film = UIImage(cgImage: inner)
        }
        films.setObject(film, forKey: picture)
        return film
    }
}
