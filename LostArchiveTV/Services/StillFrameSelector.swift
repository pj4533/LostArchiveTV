//
//  StillFrameSelector.swift
//  LostArchiveTV
//

import Foundation

/// Finds a still picture of a video, to show until the video itself can play.
///
/// The Internet Archive keeps small frames of most videos, named after the second they were taken at:
/// `GasolineAge.thumbs/GasolineAge_000090.jpg`.
enum StillFrameSelector {
    /// The frame of `file` nearest to `seconds`, or nil when the item has no frames of that video.
    static func frame(of file: ArchiveFile, near seconds: Double, in files: [ArchiveFile]) -> ArchiveFile? {
        let byName = Dictionary(files.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let video = PlayableFileSelector.rootOriginal(of: file, in: byName)
        return files
            .filter { $0.format == "Thumbnail" && ($0.original == video || $0.original == file.name) }
            .compactMap { frame in time(ofFrameNamed: frame.name).map { (frame: frame, distance: abs($0 - seconds)) } }
            .min { ($0.distance, $0.frame.name) < ($1.distance, $1.frame.name) }?
            .frame
    }

    static func time(ofFrameNamed name: String) -> Double? {
        let stem = name.split(separator: "/").last?.split(separator: ".").first ?? ""
        guard let digits = stem.split(separator: "_").last, digits.count >= 4 else { return nil }
        return Int(digits).map(Double.init)
    }
}
