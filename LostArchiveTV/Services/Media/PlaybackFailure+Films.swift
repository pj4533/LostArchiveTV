//
//  PlaybackFailure+Films.swift
//  LostArchiveTV
//

import Foundation

extension PlaybackFailure {
    /// What an error of a stored film means for the queue. Nil when it is no failure of the video: the app was in the background, or
    /// only a player can show the first picture. `FilmFailure` tells the two apart.
    init?(film error: Error) {
        switch FilmFailure(error) {
        case .wrongMethod: self = .wrongMethod
        case .decodeFailed: self = .decodeFailed
        case .noResources: self = .noResources
        case .fileMissing: self = .fileMissing
        case .refused(let status): self = .refused(status)
        // What the metadata says is out of date. The next lookup is a fresh one, as after every failed attempt.
        case .replaced: self = .badAnswer
        case .unknown(let detail): self = .unknown(detail)
        case .interrupted, .needsPlayer: return nil
        }
    }
}
