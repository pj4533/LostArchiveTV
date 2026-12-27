//
//  MethodRouter.swift
//  LostArchiveTV
//

import Foundation

/// Decides in which ways a video is tried, best first. Only a table: it loads nothing and remembers nothing.
///
/// `ways(of:...)` holds the table. Its order is the one in which a method is replaced by the next after it has failed with all data in
/// hand. When a second method should start beside a slow first one is for the queue to decide.
enum MethodRouter {
    /// A kind of film for which fragments made from the index are better than the file itself. Each is switched on alone, in
    /// `PlaybackSwitches`. Without its cause `.indexed` is never the first way, only what comes after the direct one.
    enum IndexedCause: String, CaseIterable, Sendable {
        case soundApart, relabelled, silentSound, heavy, largeIndex, proRes
    }

    struct Settings: Equatable, Sendable {
        var methods: Set<PlaybackMethod> = [.direct]
        /// Discs have a switch of their own, because reading them is the newest part of the packager.
        var offersDiscImages = false
        /// From this size of the index on, waiting for all of it takes longer than making fragments.
        var indexedFromIndexBytes: Int64 = 5_000_000
        /// Bits per second from which one connection is often too slow.
        var heavyFrom = 4_000_000.0
        /// The picture goes to an Apple TV, which cannot reach the server inside this app.
        var hasExternalRoute = false
        var indexed: Set<IndexedCause> = []
    }

    enum Routing: Equatable, Sendable {
        case play([PlaybackRoute])
        case setAside(Need)
        /// There is nothing in any copy. That is evidence, and whoever can prove it decides.
        case nothing(Finding)
    }

    /// Index bytes for a second of film, at the median of the Archive.
    static let indexRate = 850.0
    /// Between sound and picture. Nearer, one connection reads both without standing still.
    static let farApart: Int64 = 2_000_000
    /// A fragment begins with a keyframe, so these are also the limits of a fragment.
    static let longestKeyframeGap = 20.0, largestKeyframeGroup = 8_000_000.0

    /// - Parameters:
    ///   - files: the copies of one video, best first, as from `PlayableFileSelector`.
    ///   - kinds: what is known of them, by file name. For the others the metadata has to do.
    ///   - decodes: what a test on this device said, see `DeviceDecoders`. Nil without a test. Only asked where `needsTest` is true.
    static func routes(for files: [ArchiveFile], kinds: [String: MediaKind], settings: Settings,
                       decodes: (MediaKind.Picture) -> Bool? = { _ in nil }) -> Routing {
        var found: [(rank: Int, part: Int, place: Int, routes: [PlaybackRoute])] = [], missing: Set<PlaybackMethod> = [], nothing: Finding?, isAllNothing = !files.isEmpty
        for file in files {
            var kind = kinds[file.name] ?? MediaKind(guessing: file)
            if kind.findings.contains(.nothingInside) {
                nothing = .nothingInside
                continue
            }
            isAllNothing = false
            var ways = Self.ways(of: kind, file, settings, decodes: kind.picture.flatMap { $0.needsTest ? decodes($0) : true })
            // Only its name says that the file is not for the player. Without the method for such files it is taken for what its
            // format says, as it always was: the name may be wrong
            if kinds[file.name] == nil, MediaKind.isNamedAgainstItsWord(file), !ways.contains(where: settings.methods.contains) {
                kind = MediaKind(believingTheWordOf: file)
                ways = Self.ways(of: kind, file, settings, decodes: nil)
            }
            let isOffered = kind.container != .discImage || settings.offersDiscImages
            let enabled = isOffered ? ways.filter { settings.methods.contains($0) } : []
            if enabled.isEmpty {
                missing.formUnion(ways)
            } else {
                let isSilent = losesSound(kind), rank = rank(kind, ways)
                let routes = enabled.map { PlaybackRoute(file: file, method: $0, isSilent: isSilent && $0 == .direct || kind.findings.contains(.noIndex)) }
                // A file that was expected to play as it is, and does not, has other copies that probably do, and they start much
                // sooner than a film that is packaged. So what is packaged only after the file itself has failed comes after the
                // first ways of all copies of its rank, and so does a copy that is packaged in any case.
                let direct = enabled.firstIndex(of: .direct) ?? -1
                let later = enabled.indices.filter { $0 > direct && [.packagedCopy, .packagedConvert].contains(enabled[$0]) }
                found.append((rank, 0, found.count, routes.indices.filter { !later.contains($0) }.map { routes[$0] }))
                found.append((rank, 1, found.count, later.map { routes[$0] }))
            }
        }
        if let nothing, isAllNothing { return .nothing(nothing) }
        guard !found.isEmpty else { return .setAside(.method(missing)) }
        // Within a rank the order of the copies stays
        return .play(found.sorted { ($0.rank, $0.part, $0.place) < ($1.rank, $1.part, $1.place) }.flatMap(\.routes))
    }

    /// Whole copies that play without converting go first, then those that need it, then damaged ones.
    private static func rank(_ kind: MediaKind, _ ways: [PlaybackMethod]) -> Int {
        if !kind.findings.isDisjoint(with: [.brokenOff, .endOnly, .startOverwritten, .noIndex]) { return 2 }
        return ways.first == .packagedConvert || kind.picture?.isAdvancedSimple == true ? 1 : 0
    }

    // MARK: - The table

    /// Every method that can play such a file, whether it is enabled or not. Empty when nobody has found one yet.
    ///
    /// - Parameter decodes: whether the device decodes the picture. Nil when that is not known.
    static func ways(of kind: MediaKind, _ file: ArchiveFile, _ settings: Settings, decodes: Bool?) -> [PlaybackMethod] {
        guard kind.findings.isDisjoint(with: [.zerosAtStart, .nothingInside]) else { return [] }
        // See `DamagedFilm`. Without an index there are only pictures, which are copied or nothing
        if kind.findings.contains(.noIndex) { return [.packagedCopy] }
        let packaged: [PlaybackMethod] = decodes != false && kind.picture.map(isCopied) ?? true ? [.packagedCopy, .packagedConvert] : [.packagedConvert]
        if !kind.findings.isDisjoint(with: [.endOnly, .startOverwritten]) { return [.indexed] + packaged }

        switch kind.container {
        case .mp4, .quickTime: return boxed(kind, file, settings, decodes: decodes, packaged: packaged)
        case .transport: return canBeListed(kind) ? [.transport] + packaged : packaged
        // WebM is Matroska for VP8, VP9 and AV1. Copying is tried for nothing, but for AV1 on a phone that decodes it, and a film
        // that is converted leaves such pictures as they are too
        case .matroska: return kind.picture == nil && isWebM(file) ? [.packagedConvert] : packaged
        case .discImage: return kind.findings.contains(.pspDisc) ? packaged : [.packagedConvert]
        // The picture decides once it is known. Until then: these hardly ever hold one that can be copied
        case .avi, .windowsMedia, .flash, .ogg, .mpegProgram, .realMedia: return kind.picture == nil ? [.packagedConvert] : packaged
        case .unknown: return [.direct] + packaged
        }
    }

    private static func boxed(_ kind: MediaKind, _ file: ArchiveFile, _ settings: Settings, decodes: Bool?,
                              packaged: [PlaybackMethod]) -> [PlaybackMethod] {
        let indexed: [PlaybackMethod] = canBeIndexed(kind, file) ? [.indexed] : []
        let causes = settings.indexed
        if let picture = kind.picture {
            if decodes == false { return [.packagedConvert] }
            // AVPlayer shows black, so without its cause there is no other way through the index
            if picture.isRelabelled { return (causes.contains(.relabelled) ? indexed : []) + packaged }
            // Without a test nobody expects AVPlayer to show it
            if picture.format == "av01" { return decodes == true ? [.packagedCopy, .direct, .packagedConvert] : packaged }
            if !playsDirectly(picture) { return packaged }
            if picture.isProRes { return causes.contains(.proRes) ? indexed + [.direct] + packaged : [.direct] + indexed + packaged }
        }
        // Where the index cannot help, the order of the other methods is not a matter of these causes
        if losesSound(kind), indexed.isEmpty || causes.contains(.silentSound) { return indexed + packaged + [.direct] }

        let bitrate = file.averageBitrate ?? 0
        let indexBytes = kind.index.map { Int64($0.count) } ?? Int64((file.duration ?? 0) * indexRate)
        let isSoundApart = PlayableFileSelector.soundApartFormats.contains(file.format ?? "") || kind.soundGap ?? 0 >= farApart
        let isLarge = indexBytes >= settings.indexedFromIndexBytes
        if settings.hasExternalRoute { return [.direct] + indexed + packaged }
        if isSoundApart, indexed.isEmpty || causes.contains(.soundApart) { return indexed + packaged.prefix(1) + [.direct] + packaged.dropFirst() }
        if isLarge, indexed.isEmpty, kind.container == .quickTime, kind.picture.map(isCopied) ?? false {
            return [.packagedCopy, .direct, .packagedConvert]
        }
        let isIndexedFirst = isLarge && causes.contains(.largeIndex) || bitrate >= settings.heavyFrom && causes.contains(.heavy)
        return isIndexedFirst ? indexed + [.direct] + packaged : [.direct] + indexed + packaged
    }

    /// By its name or the word of the Archive. What is inside is not known then.
    static func isWebM(_ file: ArchiveFile) -> Bool { file.format == "WebM" || file.name.lowercased().hasSuffix(".webm") }

    /// `IndexedSession` looks again and refuses what it cannot carry. This saves the attempt.
    private static func canBeIndexed(_ kind: MediaKind, _ file: ArchiveFile) -> Bool {
        guard kind.findings.isDisjoint(with: [.fragmented, .compressedIndex]) else { return false }
        if let gap = kind.keyframeGap, gap >= longestKeyframeGap || gap * (file.averageBitrate ?? 0) / 8 >= largestKeyframeGroup { return false }
        guard kind.level > .metadata else { return true }
        guard let picture = kind.picture, kind.index != nil else { return false }
        return CarriedFormats.pictures.contains(picture.format) && kind.sound.allSatisfy { CarriedFormats.sounds.contains($0) }
    }

    /// AVPlayer takes pieces of the file as they are, if they hold what broadcasts for it may hold.
    private static func canBeListed(_ kind: MediaKind) -> Bool {
        !kind.findings.contains(.timedPackets) && kind.picture?.format == "avc1" && kind.picture?.needsTest == false
            && kind.sound.allSatisfy { ["mp4a.40.2", "ac-3"].contains($0) }
    }

    /// The packager leaves these pictures as they are. The others are converted.
    private static func isCopied(_ picture: MediaKind.Picture) -> Bool { ["avc1", "hvc1", "av01"].contains(picture.format) }

    /// Old kinds for which no iPhone has a decoder. A kind that is not on the list is tried: nobody knows about it.
    private static let withoutDecoder: Set<String> = [
        "cvid", "SVQ1", "SVQ3", "rle ", "rpza", "smc ", "8BPS", "tiff", "raw ", "png ", "gif ", "dvc ", "dvcp", "dvpp", "dv5n", "dv5p", "dvh5", "dvh6",
        "IV31", "IV32", "IV41", "IV50", "h261", "h263", "s263", "mjpb", "vp08", "vp09", "WMV3", "WVC1", "vc-1", "DIVX", "XVID", "3IVX", "3IV2",
        "mp4v.60", "mp4v.61", "mp4v.62", "mp4v.63", "mp4v.64", "mp4v.65", "mp4v.6a",
    ]

    private static func playsDirectly(_ picture: MediaKind.Picture) -> Bool {
        !picture.isRelabelled && picture.format != "av01" && !withoutDecoder.contains(picture.format)
    }

    /// Kinds of sound that AVPlayer leaves out in MP4 files. MP3 is one, although it plays in QuickTime files.
    private static func losesSound(_ kind: MediaKind) -> Bool {
        let silent = ["mp4a.dd", "mp4a.a9", "mp4a.ac", "dtsc", "dtsh", "dtsl", "mp2", "samr"]
        return kind.sound.contains { silent.contains($0) || $0 == ".mp3" && kind.container == .mp4 }
    }

    /// Whether AVFoundation plays the file as it is, with its sound. Then a part of it can be saved from the file itself.
    static func isReadWhole(_ kind: MediaKind?) -> Bool {
        guard let kind else { return true }
        // Without its start or its index nobody opens the file but `DamagedFilm`
        guard kind.findings.isDisjoint(with: [.endOnly, .startOverwritten, .noIndex]) else { return false }
        return [.mp4, .quickTime].contains(kind.container) && kind.picture.map(playsDirectly) ?? true && !losesSound(kind)
    }

    // MARK: - Time

    /// Seconds until a video can start, when nothing of it is there yet. From single measurements, so only good for an order.
    ///
    /// - Parameter usual: what such a load takes from the Archive now, see `ServerRecord.usualSeconds`.
    static func expectedSeconds(_ route: PlaybackRoute, kind: MediaKind?, usual: Double?) -> Double {
        let isHeavy = (route.file.averageBitrate ?? 0) >= 8_000_000
        switch route.method {
        case .direct: return usual ?? 2 * ServerRecord.scale(duration: route.file.duration)
        case .indexed: return isHeavy && kind?.picture?.format == "hvc1" ? 13 : kind?.isIndexAtEnd == true ? 4 : 3
        case .transport: return 2.5
        case .packagedCopy: return kind?.sound.contains("mp4a.latm") == true ? 5 : 2
        case .packagedConvert: return [.mpegProgram, .discImage].contains(kind?.container) ? 10 : 3
        }
    }
}
