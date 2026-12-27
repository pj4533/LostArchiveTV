//
//  FilmSource.swift
//  LostArchiveTV
//

import Foundation

/// What a session is made from: one file, played in one of the methods that need the byte store.
struct FilmSource: Equatable, Sendable {
    let file: ArchiveFile
    let method: PlaybackMethod
    /// Every address of the file, in the order to try them.
    let mirrors: [URL]

    func stored(identifier: String) -> StoreFile {
        StoreFile(identifier: identifier, name: file.name, mirrors: mirrors, size: file.byteCount, version: file.mtime?.value)
    }
}
