//
//  StoreFile.swift
//  LostArchiveTV
//

import CryptoKit
import Foundation

/// A file of the Internet Archive as the byte store knows it: one content, reachable at several addresses.
struct StoreFile: Hashable, Sendable {
    /// The item, so that refusals can be counted per item.
    let identifier: String
    let name: String
    /// Every address of the file, in the order to try them. They can name servers, so never store them.
    let mirrors: [URL]
    /// The size the metadata states. When the servers say otherwise, reading fails with `RangeStoreError.changed`.
    let size: Int64?
    /// Anything that changes with the content, such as the modification time in the metadata.
    let version: String?

    /// Where to ask for an address. In a test of the swiping that is a server on this Mac.
    static let loadable: @Sendable (URL) -> URL = { ArchiveAddress.loadable($0) }

    init(identifier: String, name: String, mirrors: [URL], size: Int64? = nil, version: String? = nil, loadable: (URL) -> URL = Self.loadable) {
        self.identifier = identifier
        self.name = name
        // On that one server, all mirrors can be the same place
        self.mirrors = mirrors.map(loadable).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        self.size = size
        self.version = version
    }

    /// Every server that the metadata names, then the permanent address, which finds the file after a move.
    init(identifier: String, file: ArchiveFile, metadata: ArchiveMetadata, loadable: (URL) -> URL = Self.loadable) {
        let permanent = ArchiveAddress.download(identifier: identifier, file: file.name)
        self.init(identifier: identifier, name: file.name,
                  mirrors: ArchiveAddress.allDirect(metadata: metadata, file: file.name) + [permanent].compactMap { $0 },
                  size: file.byteCount, version: file.mtime?.value, loadable: loadable)
    }

    /// The same file with the size that the servers state.
    func resized(to size: Int64) -> StoreFile {
        StoreFile(identifier: identifier, name: name, mirrors: mirrors, size: size, version: version)
    }

    /// The same file at other addresses, each of them once.
    func at(_ mirrors: [URL]) -> StoreFile {
        StoreFile(identifier: identifier, name: name, mirrors: mirrors, size: size, version: version)
    }

    /// Names the file in memory and on disk. Independent of the addresses, because items move between servers.
    var key: String {
        SHA256.hash(data: Data("\(identifier)\n\(name)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Who waits for the bytes. Higher ones get the next free connection.
enum StorePriority: Int, Comparable, Sendable {
    case stock, neighbour, current

    static func < (lhs: StorePriority, rhs: StorePriority) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The only ways reading can end without the bytes. Slow, silent and failing servers are not among them: the store goes on
/// asking until the reader's task is cancelled.
enum RangeStoreError: Error, Equatable {
    /// Every address refused the file, with these statuses (401, 403, 404, 410 or 416). Not proof by itself: a client that
    /// is blocked sees the same, see `ArchiveThrottle.isBlocked`.
    case refused([URL: Int])
    /// The file on the servers has another size than the one that was asked for. Nothing that was read before belongs to it.
    case changed(size: Int64)
    /// The range begins behind the end of the file.
    case outside(size: Int64)
    case noAddress
}

/// What the store knows about the loading of one file. Every number is exact.
struct StoreCounts: Equatable, Sendable {
    /// Bytes of content that came over the network, also those that were loaded twice.
    var network: Int64 = 0
    /// Bytes in memory now, also of blocks that are not complete yet.
    var held: Int64 = 0
    /// Bytes on disk now.
    var stored: Int64 = 0
    /// Bytes that readers wait for and that are not here yet.
    var missing: Int64 = 0
    /// `ProcessInfo.systemUptime` when the last byte came.
    var lastByteAt: Double?
    /// The last status of each address that answered.
    var lastStatus: [URL: Int] = [:]
}
