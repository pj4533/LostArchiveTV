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
    /// `-FixedHosts ia800100.us.archive.org=1235,...`: these hosts have a port of their own on the server. The byte store counts
    /// connections and trouble by host and port. With one port for all, a single bad server would slow every film down.
    static let hostsArgument = "-FixedHosts"
    /// Set when the app was launched with `-FixedFeed http://127.0.0.1:1234`.
    /// Task-local so that a test can set another one.
    @TaskLocal static var active = FixedFeed(arguments: ProcessInfo.processInfo.arguments)

    let server: URL
    let ports: [String: Int]

    init(server: URL, ports: [String: Int] = [:]) {
        self.server = server
        self.ports = ports
    }

    init?(arguments: [String]) {
        guard let address = Self.value(of: Self.argument, in: arguments), let url = URL(string: address), url.host == "127.0.0.1" else { return nil }
        let pairs = (Self.value(of: Self.hostsArgument, in: arguments) ?? "").split(separator: ",").compactMap { pair -> (String, Int)? in
            let parts = pair.split(separator: "=")
            guard parts.count == 2, let port = Int(parts[1]), (1...65535).contains(port) else { return nil }
            return (String(parts[0]), port)
        }
        self.init(server: url, ports: Dictionary(pairs, uniquingKeysWith: { $1 }))
    }

    private static func value(of name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    /// Where the server on this Mac keeps what an archive.org address leads to. Its first folder is the name of the host.
    func local(_ url: URL) -> URL {
        guard ArchiveAddress.isArchiveHost(url), let host = url.host else { return url }
        let address = ports[host].map { "http://127.0.0.1:\($0)" } ?? server.absoluteString
        return URL(string: "\(address)/\(host)\(url.path(percentEncoded: true))") ?? url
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
