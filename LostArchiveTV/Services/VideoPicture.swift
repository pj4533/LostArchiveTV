//
//  VideoPicture.swift
//  LostArchiveTV
//

import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

/// A decoded picture of a video as a small JPEG. A video without a player shows it until its next player has the same
/// picture, so nobody sees the change.
enum VideoPicture {
    /// Enough for the width of a phone. About 50 to 100 kB.
    private static let longestSide = 960.0

    /// - Parameter size: how the player shows the video. Its pixels need not be square.
    /// - Returns: nil when the picture would need more than another scale, for example a rotation.
    static func data(from buffer: CVPixelBuffer, shownAs size: CGSize) -> Data? {
        var picture: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &picture)
        return picture.flatMap { data(from: $0, shownAs: size) }
    }

    /// For a picture that was decoded without a player.
    static func data(from first: FirstPicture) -> Data? {
        let turn = first.transform
        guard turn.a == 1, turn.b == 0, turn.c == 0, turn.d == 1 else { return nil }
        return data(from: first.image, shownAs: first.size)
    }

    static func data(from picture: CGImage, shownAs size: CGSize) -> Data? {
        let width = Double(picture.width), height = Double(picture.height)
        guard width > 0, height > 0, size.width > 0, size.height > 0, (size.width >= size.height) == (width >= height) else { return nil }
        let scale = min(1, longestSide / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        guard let context = CGContext(
            data: nil, width: Int(target.width), height: Int(target.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(picture, in: CGRect(origin: .zero, size: target))
        let data = NSMutableData()
        guard let scaled = context.makeImage(),
              let file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, scaled, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}
