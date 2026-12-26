//
//  PlayableFileSelector+Methods.swift
//  LostArchiveTV
//

import Foundation

extension PlayableFileSelector {
    /// Whether the app can offer the file with these methods. With `.direct` alone it is what `isPlayable(_:)` says: files of other
    /// kinds are offered from the moment on when there is more than one way to play them.
    static func isPlayable(_ file: ArchiveFile, _ settings: MethodRouter.Settings) -> Bool {
        if isPlayable(file) { return true }
        if file.isPrivate || file.byteCount.map({ $0 <= 0 }) ?? false { return false }
        let kind = MediaKind(guessing: file)
        guard kind.container != .unknown, kind.container != .discImage || settings.offersDiscImages else { return false }
        return MethodRouter.ways(of: kind, file, settings, decodes: nil).contains { $0 != .direct && settings.methods.contains($0) }
    }
}
