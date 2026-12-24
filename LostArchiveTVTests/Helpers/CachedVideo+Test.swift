import AVFoundation
import Foundation
@testable import LATV

extension CachedVideo {
    static func test(_ identifier: String, startPosition: Double = 0) -> CachedVideo {
        let url = URL(fileURLWithPath: "/dev/null/\(identifier).mp4")
        return CachedVideo(
            identifier: identifier,
            collection: "test",
            metadata: ArchiveMetadata(
                files: [],
                metadata: ItemMetadata(identifier: identifier, title: "Title \(identifier)", description: "Description")
            ),
            mp4File: ArchiveFile(name: "\(identifier).mp4", format: "MPEG4", size: "1000", length: "120"),
            videoURL: url,
            asset: AVURLAsset(url: url),
            startPosition: startPosition,
            addedToFavoritesAt: nil,
            totalFiles: 1
        )
    }
}
