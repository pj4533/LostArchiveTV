//
//  PlaybackSwitches.swift
//  LostArchiveTV
//

import Foundation

/// The one place where ways of playing and kinds of film are switched on. Read them as `MethodRouter.Settings.app`.
///
/// A kind of film is switched on by adding its cause to `indexed`, once it has passed its own checks. Which are on, which are not,
/// and why: "What is on" in docs/playback_methods.md. In debug builds the launch arguments
/// `-Methods direct,indexed` and `-Indexed soundApart,heavy` replace the two sets, for measurements, and `-HeavyFrom 4` says from how
/// many megabits a second a film is heavy.
enum PlaybackSwitches {
    static let methods: Set<PlaybackMethod> = [.direct, .indexed, .packagedCopy, .packagedConvert]
    static let indexed: Set<MethodRouter.IndexedCause> = [.relabelled, .silentSound]
    /// Bits per second from which `.heavy` applies.
    static let heavyFrom = 8_000_000.0
    static let offersDiscImages = false

    /// - Parameter hasPackager: without the library the packaged methods can play nothing, so they must not be offered either: items
    ///   that only they can play would come into the feed and be passed over there.
    static func settings(arguments: [String], hasExternalRoute: Bool, hasPackager: Bool = PackagerLibrary.isIncluded) -> MethodRouter.Settings {
        var settings = MethodRouter.Settings(methods: methods, offersDiscImages: offersDiscImages, heavyFrom: heavyFrom,
                                             hasExternalRoute: hasExternalRoute, indexed: indexed)
#if DEBUG
        // Without a method every video would be set aside, so a value with no known word changes nothing
        if let words = words(after: "-Methods", in: arguments) {
            let named = Set(words.compactMap(PlaybackMethod.init(rawValue:)))
            if !named.isEmpty { settings.methods = named }
        }
        if let words = words(after: "-Indexed", in: arguments) {
            settings.indexed = Set(words.compactMap(MethodRouter.IndexedCause.init(rawValue:)))
        }
        if let megabits = words(after: "-HeavyFrom", in: arguments)?.first.flatMap(Double.init), megabits > 0 {
            settings.heavyFrom = megabits * 1_000_000
        }
#endif
        if !hasPackager { settings.methods.subtract([.packagedCopy, .packagedConvert]) }
        // With nothing left a video is played as it always was
        if settings.methods.isEmpty { settings.methods = [.direct] }
        return settings
    }

#if DEBUG
    private static func words(after name: String, in arguments: [String]) -> [String]? {
        guard let place = arguments.firstIndex(of: name), place + 1 < arguments.count else { return nil }
        return arguments[place + 1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
#endif
}

extension MethodRouter.Settings {
    /// What this build does now. Ask again for each video: the external route changes while the app runs.
    static var app: MethodRouter.Settings {
        PlaybackSwitches.settings(arguments: ProcessInfo.processInfo.arguments,
                                  hasExternalRoute: ExternalRoute.shared.hasExternalRoute)
    }
}
