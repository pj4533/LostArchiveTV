//
//  FragmentPlaylist.swift
//  LostArchiveTV
//

import Foundation

/// The list from which AVPlayer plays a film in fragments.
///
/// It names all fragments with their lengths and an end, also those that are not made yet. Only with that does the player
/// know the length of the film from the start, and jumps go to the right fragment without loading what lies between.
enum FragmentPlaylist {
    static let name = "film.m3u8"
    static let headerName = "init.mp4"

    static func pieceName(_ piece: Int) -> String { "\(piece).m4s" }

    /// The fragment a name stands for. Nil for anything else.
    static func piece(named name: String) -> Int? {
        guard name.hasSuffix(".m4s"), let piece = Int(name.dropLast(4)), piece >= 0, pieceName(piece) == name else { return nil }
        return piece
    }

    /// - Parameter seconds: the length of each fragment. Each must begin with a keyframe.
    static func text(seconds: [Double]) -> String {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:\(Int((seconds.max() ?? 1).rounded(.up)))",
                     "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-INDEPENDENT-SEGMENTS", "#EXT-X-MAP:URI=\"\(headerName)\""]
        for (piece, length) in seconds.enumerated() {
            lines += [String(format: "#EXTINF:%.5f,", locale: Locale(identifier: "en_US_POSIX"), length), pieceName(piece)]
        }
        return (lines + ["#EXT-X-ENDLIST", ""]).joined(separator: "\n")
    }
}
