//
//  PlaybackMethod.swift
//  LostArchiveTV
//

import Foundation

/// How a file reaches AVPlayer. Never shown to the user.
enum PlaybackMethod: String, Codable, CaseIterable, Sendable {
    /// AVPlayer loads the address itself.
    case direct
    /// In fragments that the app makes from the index of the file, see `IndexedSession`.
    case indexed
    /// As a list of byte ranges of a transport stream. Was measured and is not built for now.
    case transport
    /// Put into another container, with the picture as it is.
    case packagedCopy
    /// Converted to a picture that every device decodes.
    case packagedConvert
}

/// Why a video waits for something the app cannot do yet. Not proof against the video. Never shown, and never stored beyond the session.
enum Need: Equatable, Sendable {
    /// Any one of these would do, and none is enabled. Empty: nobody has found a way to play such a file yet.
    case method(Set<PlaybackMethod>)
    /// A conversion that this device has no room for at the moment.
    case memory
}

/// One way to play one copy of a video.
struct PlaybackRoute: Equatable, Sendable, Identifiable {
    let file: ArchiveFile
    let method: PlaybackMethod
    /// The picture plays, but iOS leaves the sound out without a word. Better than nothing, and to be logged as `sound_missing`.
    var isSilent = false

    var id: String { "\(method.rawValue)/\(file.name)" }

}
