//
//  FixedFeed.swift
//  LostArchiveTV
//

#if DEBUG
import Foundation
import OSLog

/// For `scripts/swipetest.py run --fixed`: the home feed plays a fixed list of generated videos, always in the same order and from the
/// same places, and everything comes from a server on this Mac with set delays and speeds. Random videos from live servers
/// say little about whether a new build is slower than the last one.
///
/// Only the list and the address behind each request are different. The metadata, the choice of files and servers, and the
/// queue are the real ones. Not in release builds.
struct FixedFeed: Sendable {
    static let argument = "-FixedFeed"
    /// Set when the app was launched with `-FixedFeed http://127.0.0.1:1234`.
    static let active = FixedFeed(arguments: ProcessInfo.processInfo.arguments)

    let server: URL

    init(server: URL) { self.server = server }

    init?(arguments: [String]) {
        guard let index = arguments.firstIndex(of: Self.argument), arguments.indices.contains(index + 1),
              let url = URL(string: arguments[index + 1]), url.host == "127.0.0.1" else { return nil }
        server = url
    }

    /// Where the server on this Mac keeps what an archive.org address leads to. Its first folder is the name of the host.
    func local(_ url: URL) -> URL {
        guard ArchiveAddress.isArchiveHost(url), let host = url.host else { return url }
        return URL(string: "\(server.absoluteString)/\(host)\(url.path(percentEncoded: true))") ?? url
    }

    /// The place in the video to start from, as a share of the possible ones. The same in every run.
    static func startShare(_ identifier: String) -> Double {
        let sum = identifier.utf8.reduce(UInt64(5381)) { $0 &* 33 &+ UInt64($1) }
        // The names differ only in their last letters. The multiplication spreads them.
        return Double((sum &* 0x9E37_79B9_7F4A_7C15) >> 44) / Double(1 << 20)
    }

    @MainActor
    func source() -> RandomFeedSource {
        let list = FixedList(url: server.appendingPathComponent("list"))
        return RandomFeedSource { count, _, _ in try await list.take(count) }
    }
}

/// Deals the entries of the list in their order, and then from the beginning again.
private actor FixedList {
    private let url: URL
    private var names: [String] = []
    private var dealt = 0

    init(url: URL) { self.url = url }

    func take(_ count: Int) async throws -> [ArchiveIdentifier] {
        if names.isEmpty { names = try await JSONDecoder().decode([String].self, from: URLSession.shared.data(from: url).0) }
        guard !names.isEmpty else { return [] }
        defer { dealt += count }
        return (dealt..<dealt + count).map { ArchiveIdentifier(identifier: names[$0 % names.count], collection: "fixed") }
    }
}
#endif
