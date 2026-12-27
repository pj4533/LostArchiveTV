//
//  PlayableFileSelector+Methods.swift
//  LostArchiveTV
//
//  Files that iOS does not play by itself. They are offered as soon as a packaged method is switched on, and only those kinds that
//  this method plays.
//

import Foundation

extension PlayableFileSelector {
    /// Whether the app can offer the file with these methods. Without a packaged one it is what `isPlayable(_:)` says. `.indexed`
    /// alone adds nothing: it only helps files that are offered anyway.
    static func isPlayable(_ file: ArchiveFile, _ settings: MethodRouter.Settings) -> Bool {
        if isPlayable(file) { return true }
        let packaged = settings.methods.intersection([.packagedCopy, .packagedConvert])
        if packaged.isEmpty || file.isPrivate || file.byteCount.map({ $0 <= 0 }) ?? false { return false }
        let kind = MediaKind(guessing: file)
        guard kind.container != .unknown, kind.container != .discImage || settings.offersDiscImages else { return false }
        // The format of a sound file can look like that of a video: "Ogg Vorbis"
        return !packaged.isDisjoint(with: packagedWays(of: kind, file, settings)) && !isSomethingElse(file)
    }

    /// The packaged methods that can be expected to play the file, best first.
    private static func packagedWays(of kind: MediaKind, _ file: ArchiveFile, _ settings: MethodRouter.Settings) -> [PlaybackMethod] {
        // The router takes WebM for Matroska, which it is. But it is made for VP8, VP9 and AV1, and most iPhones decode none of them
        let isWebM = file.format == "WebM" || file.name.lowercased().hasSuffix(".webm")
        return MethodRouter.ways(of: kind, file, settings, decodes: isWebM ? false : nil).filter { $0 == .packagedCopy || $0 == .packagedConvert }
    }

    /// The files that count as videos. RealMedia is for items without any other: usually it is a tiny copy that somebody made for
    /// modems, under a name that does not show what it is a copy of.
    static func offered(_ files: [ArchiveFile], _ settings: MethodRouter.Settings) -> [ArchiveFile] {
        let videos = files.filter { isPlayable($0, settings) }
        let others = videos.filter { isPlayable($0) || MediaKind(guessing: $0).container != .realMedia }
        return others.isEmpty ? videos : others
    }

    /// Behind every copy that iOS plays: those start sooner, and one of them is all that most videos need. What is only copied goes
    /// before what has to be converted.
    static func rankOfOtherKind(_ file: ArchiveFile, _ settings: MethodRouter.Settings) -> Int {
        if isHuge(file) { return 10 }
        return packagedWays(of: MediaKind(guessing: file), file, settings).first == .packagedConvert ? 9 : 8
    }
}
