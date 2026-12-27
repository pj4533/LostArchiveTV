//
//  MP4Build.swift
//  LostArchiveTV
//

import Foundation

/// Writes boxes of an MP4 file.
enum MP4Build {
    static func number(_ value: Int, _ width: Int) -> Data {
        Data((0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * (width - 1 - $0))) })
    }

    static func box(_ type: String, _ parts: Data...) -> Data { box(type, parts) }

    static func box(_ type: String, _ parts: [Data]) -> Data {
        var data = number(8 + parts.reduce(0) { $0 + $1.count }, 4) + Data(type.utf8)
        parts.forEach { data.append($0) }
        return data
    }

    /// A box that begins with a version and flags.
    static func full(_ type: String, version: Int = 0, flags: Int = 0, _ parts: Data...) -> Data {
        box(type, [number(version << 24 | flags, 4)] + parts)
    }
}

extension Data {
    /// Adds a number of 32 bits. The rows of a fragment are thousands of them.
    mutating func append32(_ value: Int64) {
        Swift.withUnsafeBytes(of: UInt32(truncatingIfNeeded: value).bigEndian) { append(contentsOf: $0) }
    }
}
