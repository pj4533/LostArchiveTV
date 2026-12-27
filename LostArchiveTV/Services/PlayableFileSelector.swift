//
//  PlayableFileSelector.swift
//  LostArchiveTV
//

import Foundation
import UniformTypeIdentifiers

/// Decides which files of an Internet Archive item are separate videos, and which copy of each to stream.
///
/// An item usually holds several encodings of one video: the upload (often hundreds of megabytes) plus smaller
/// copies the Archive made from it. This is the only place that groups them, so the file chosen for playback
/// and the file count shown in the app always agree.
///
/// Which kinds of files count is a matter of the ways to play that are switched on (`settings`). Without them it is what iOS plays.
enum PlayableFileSelector {
    /// Above this average bitrate an upload is too heavy to stream while any other copy exists.
    static let hugeBitrate = 8_000_000.0
    /// Size limit used when the length, and so the bitrate, is unknown.
    static let hugeByteCount: Int64 = 2_000_000_000
    /// A copy shorter than this share of its original is treated as cut short.
    static let minimumLengthShare = 0.85
    /// Formats of copies that old uploads brought along, with all pictures first and all sound after them. The
    /// player shows nothing of such a file until it has both, so any other copy of the video is better.
    static let soundApartFormats: Set<String> = ["64Kb MPEG4", "256Kb MPEG4", "HiRes MPEG4"]
    /// The name endings of those copies. Unlike `.ia` and `_512kb`, uploaders use them for other things too, so the name alone
    /// says nothing, see `isUploadedCopy(_:of:)`.
    private static let uploadMarkers = ["_64kb", "_256kb", "_edit"]
    /// Two encodings of one video differ by less than this share of its length.
    static let copyLengthDifference = 0.02

    /// One file per distinct video, in a stable, natural name order (`Part 2` before `Part 10`).
    static func selectFiles(from files: [ArchiveFile], settings: MethodRouter.Settings = .init()) -> [ArchiveFile] {
        videos(in: files, settings: settings).compactMap(\.first)
    }

    /// Every playable copy of the video that `name` is a copy of, best first. When the best copy will not load,
    /// the next one holds the same video.
    static func copies(of name: String, in files: [ArchiveFile], settings: MethodRouter.Settings = .init()) -> [ArchiveFile] {
        videos(in: files, settings: settings).first { $0.contains { $0.name == name } } ?? []
    }

    /// The copies of a video whose file is no longer there. The Archive replaces and renames the copies it makes.
    /// - Parameter file: what was known about it. Without format and length, a file like `X_edit` is a video of its own.
    static func copies(ofMissing file: ArchiveFile, in files: [ArchiveFile], settings: MethodRouter.Settings = .init()) -> [ArchiveFile] {
        let bases = byBaseName(files)
        let key = videoKey(for: file, among: bases)
        return videos(in: files, settings: settings).first { $0.contains { videoKey(for: $0, among: bases) == key } } ?? []
    }

    /// The distinct videos of an item in name order, each with its copies, best first.
    static func videos(in files: [ArchiveFile], settings: MethodRouter.Settings = .init()) -> [[ArchiveFile]] {
        let byName = Dictionary(files.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let bases = byBaseName(files)
        var groups: [String: [ArchiveFile]] = [:]
        for file in offered(files, settings) {
            let root = rootOriginal(of: file, in: byName)
            // An upload that is not in the list has only a name. Its copy has the same length.
            let known = byName[root] ?? ArchiveFile(name: root, format: file.format, size: nil, length: file.length)
            groups[videoKey(for: known, among: bases), default: []].append(file)
        }
        return groups
            .sorted { orderedBefore($0.key, $1.key) }
            .map { _, copies in copies.sorted { preference($0, in: byName, settings) < preference($1, in: byName, settings) } }
    }

    /// Whether the player can use the file. Empty files are leftovers of failed encodes, and private ones are not served.
    static func isPlayable(_ file: ArchiveFile) -> Bool {
        if let byteCount = file.byteCount, byteCount <= 0 { return false }
        // Every server answers 401 or 403, with and without a login. TV recordings are the usual case.
        if file.isPrivate { return false }
        if file.name.lowercased().hasSuffix(".mp4") { return true }
        return ["h.264 IA", "h.264", "MPEG4"].contains(file.format ?? "")
    }

    // MARK: - Items without a playable file

    /// Why an item has nothing to offer. Only a list in which every file is known to be something else counts as one without
    /// a video. Whatever could be a video leaves the question open.
    static func reasonForNothing(in files: [ArchiveFile], enabled: Set<PlaybackMethod> = [.direct]) -> PlaybackFailure {
        // Every item has at least its own metadata files
        guard !files.isEmpty else { return .itemMissing }
        let videos = files.filter { !isSomethingElse($0) && $0.byteCount != 0 }
        if videos.isEmpty { return .noVideoInItem }
        if videos.allSatisfy(\.isPrivate) { return .everyVideoPrivate }
        return .needs(.method(Set(PlaybackMethod.allCases).subtracting(enabled)))
    }

    /// Words in the formats of files that the Archive makes itself, or that hold sound, pictures or text.
    private static let otherFormats = ["metadata", "item tile", "bittorrent", "thumb", "jpeg", "png", "animated gif", "mp3", "flac", "wave",
                                       "vorbis", "pdf", "text", "djvu", "epub", "spectrogram", "columbia peaks", "subrip", "web video text"]

    static func isSomethingElse(_ file: ArchiveFile) -> Bool {
        if isPlayable(file) { return false }
        let format = (file.format ?? "").lowercased()
        if otherFormats.contains(where: format.contains) { return true }
        // Films, under the name ending of sound files
        if format == "ogg theora" { return false }
        // Sound, under the format of films. The system does not know the name ending
        if file.name.lowercased().hasSuffix(".mka") { return true }
        guard let type = UTType(filenameExtension: (file.name as NSString).pathExtension), !type.isDynamic else { return false }
        return [UTType.image, .audio, .text, .pdf, .xml, .json, .spreadsheet, .presentation, .font].contains { type.conforms(to: $0) }
            && !type.conforms(to: .movie)
    }

    // MARK: - Grouping

    /// Follows `original` links up to the uploaded file. The link can name a file that is not in the list.
    static func rootOriginal(of file: ArchiveFile, in byName: [String: ArchiveFile]) -> String {
        var name = file.name
        var visited: Set<String> = [name]
        while let parent = byName[name]?.original, !parent.isEmpty, visited.insert(parent).inserted {
            name = parent
        }
        return name
    }

    /// The name without its extension and without the markers the Archive adds to derived copies.
    static func videoKey(for name: String) -> String {
        var key = name
        if let dot = key.lastIndex(of: "."), key[dot...].count <= 5, !key[dot...].contains("/") {
            key = String(key[..<dot])
        }
        for marker in [".ia", "_512kb"] where key.lowercased().hasSuffix(marker) && key.count > marker.count {
            key = String(key.dropLast(marker.count))
        }
        return key
    }

    /// As `videoKey(for:)`, and without the ending of an uploaded copy when the item holds the video of the name without it.
    /// - Parameter bases: all files of the item by their base name, playable or not.
    private static func videoKey(for file: ArchiveFile, among bases: [String: [ArchiveFile]]) -> String {
        let key = videoKey(for: file.name)
        for marker in uploadMarkers where key.lowercased().hasSuffix(marker) {
            let base = String(key.dropLast(marker.count))
            if let videos = bases[base], isUploadedCopy(file, of: videos) { return base }
        }
        return key
    }

    /// `Interview_edit.mp4` can be a copy of `Interview.mp4`, and as well a shorter cut of it, which nobody would ever see if it
    /// counted as a copy. The formats are given only to copies. For any other file the length has to tell.
    private static func isUploadedCopy(_ file: ArchiveFile, of videos: [ArchiveFile]) -> Bool {
        if soundApartFormats.contains(file.format ?? "") { return true }
        guard let length = file.duration else { return false }
        return videos.contains { $0.duration.map { abs($0 - length) <= $0 * copyLengthDifference } ?? false }
    }

    private static func byBaseName(_ files: [ArchiveFile]) -> [String: [ArchiveFile]] {
        Dictionary(grouping: files) { videoKey(for: $0.name) }
    }

    private static func orderedBefore(_ lhs: String, _ rhs: String) -> Bool {
        switch lhs.compare(rhs, options: [.numeric, .caseInsensitive]) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return lhs < rhs
        }
    }

    // MARK: - Choosing a copy

    /// Lower sorts first: penalty class, then size, then name, so the result never depends on input order.
    private static func preference(_ file: ArchiveFile, in byName: [String: ArchiveFile], _ settings: MethodRouter.Settings) -> (Int, Int64, String) {
        (isPlayable(file) ? rank(file, in: byName) : rankOfOtherKind(file, settings), file.byteCount ?? .max, file.name)
    }

    private static func rank(_ file: ArchiveFile, in byName: [String: ArchiveFile]) -> Int {
        if isCutShort(file, in: byName) || isBrokenOff(file, in: byName) { return 7 }
        // Behind a huge upload too: that one is slow to start, while these may not start at all.
        if soundApartFormats.contains(file.format ?? "") { return 6 }
        if file.original == nil, isHuge(file) { return 5 }
        switch file.format ?? "" {
        case "h.264 IA": return 0
        case "h.264": return 1
        case "MPEG4": return 2
        case "512Kb MPEG4": return 4
        default: return file.name.lowercased().hasSuffix("_512kb.mp4") ? 4 : 3
        }
    }

    static func isHuge(_ file: ArchiveFile) -> Bool {
        if let bitrate = file.averageBitrate { return bitrate > hugeBitrate }
        return (file.byteCount ?? 0) > hugeByteCount
    }

    /// True when a copy stops well before its original does.
    private static func isCutShort(_ file: ArchiveFile, in byName: [String: ArchiveFile]) -> Bool {
        let root = rootOriginal(of: file, in: byName)
        guard root != file.name, let original = byName[root], isShorter(file, than: original) else { return false }
        return !isBrokenOff(original, showsIn: file)
    }

    /// True for an upload that broke off, when there is a copy that holds everything that arrived.
    private static func isBrokenOff(_ file: ArchiveFile, in byName: [String: ArchiveFile]) -> Bool {
        byName.values.contains {
            $0.name != file.name && isPlayable($0) && rootOriginal(of: $0, in: byName) == file.name
                && isShorter($0, than: file) && isBrokenOff(file, showsIn: $0)
        }
    }

    private static func isShorter(_ copy: ArchiveFile, than original: ArchiveFile) -> Bool {
        guard let length = copy.duration, let originalLength = original.duration else { return false }
        return length < originalLength * minimumLengthShare
    }

    /// A length mismatch can mean that the *original* is damaged: its header promises 1983 s, but the upload broke off
    /// after 397 s, and the copy holds everything that exists (`EvolutionOfTheOilIndustry`). Such an original has fewer
    /// bits per promised second than its own smaller copy, which a sound original never has.
    private static func isBrokenOff(_ original: ArchiveFile, showsIn copy: ArchiveFile) -> Bool {
        guard let copyBitrate = copy.averageBitrate, let originalBitrate = original.averageBitrate else { return false }
        return originalBitrate < copyBitrate
    }
}
