//
//  ArchiveFile.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import Foundation

struct ArchiveFile: Codable, Equatable {
    let name: String
    let format: String?
    let size: String?
    let length: String?
    /// For a derivative, the name of the file the Internet Archive made it from.
    var original: String? = nil
    /// Set to `true` for files that the servers refuse to everybody.
    var `private`: LenientFlag? = nil
    /// When the file was last written, in seconds since 1970. With `sha1` it tells whether a file was replaced.
    var mtime: LenientText? = nil
    var sha1: LenientText? = nil
    /// `original` for what was uploaded, `derivative` for what the Archive made.
    var source: LenientText? = nil
}

/// Text that the app can do without. Anything else is read as no text, for the same reason as `LenientFlag`.
struct LenientText: Codable, Equatable {
    var value: String?

    init(_ value: String?) { self.value = value }

    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// A yes or no that some items write as text. Anything unexpected is a no, because it must not make an item unreadable.
struct LenientFlag: Codable, Equatable {
    var isSet: Bool

    init(_ isSet: Bool) { self.isSet = isSet }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        isSet = (try? value.decode(Bool.self)) ?? ((try? value.decode(String.self))?.lowercased() == "true")
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(isSet)
    }
}

extension ArchiveFile {
    /// Running time in seconds, or nil when the metadata has no usable length.
    /// Archive.org writes lengths as plain seconds, `M:SS` or `H:MM:SS`.
    var duration: Double? {
        guard let length else { return nil }
        let parts = length.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let value = Double(part), value.isFinite, value >= 0 else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds > 0 ? seconds : nil
    }

    var isPrivate: Bool { `private`?.isSet ?? false }

    var byteCount: Int64? { size.flatMap { Int64($0) } }

    /// Average bits per second over the whole file, when both size and length are known.
    var averageBitrate: Double? {
        guard let duration, let byteCount, byteCount > 0 else { return nil }
        return Double(byteCount) * 8 / duration
    }
}
