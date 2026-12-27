//
//  ArchiveAddress.swift
//  LostArchiveTV
//

import AVFoundation
import Foundation

/// Builds Internet Archive addresses. File names may contain spaces, `#`, `?`, `%` and subfolders.
enum ArchiveAddress {
    /// The permanent address of a file. This is the only form that may be stored.
    static func download(identifier: String, file: String) -> URL? {
        guard !identifier.isEmpty, !file.isEmpty else { return nil }
        return URL(string: "https://archive.org/download/\(escape(identifier))/\(escapePath(file))")
    }

    /// The file on the server that holds it now, which saves the redirect from `/download/`.
    /// Nil when the metadata lacks a server or folder, or names a host outside archive.org.
    static func direct(metadata: ArchiveMetadata, file: String) -> URL? {
        guard let server = metadata.server, let dir = metadata.dir else { return nil }
        return direct(server: server, dir: dir, file: file)
    }

    /// The file on every server that holds it: the item's own first, then the ones with a copy of the item.
    static func allDirect(metadata: ArchiveMetadata, file: String) -> [URL] {
        let others = (metadata.alternates?.workable ?? []).map { direct(server: $0.server, dir: $0.dir, file: file) }
        return ([direct(metadata: metadata, file: file)] + others).compactMap { $0 }
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private static func direct(server: String, dir: String, file: String) -> URL? {
        guard dir.hasPrefix("/"), dir.count > 1, !file.isEmpty,
              server.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil,
              let url = URL(string: "https://\(server)\(escapePath(dir))/\(escapePath(file))"),
              isArchiveHost(url) else { return nil }
        return url
    }

    static func metadata(identifier: String) -> URL? {
        identifier.isEmpty ? nil : URL(string: "https://archive.org/metadata/\(escape(identifier))")
    }

    /// The picture that exists for every item. It may show another part of the item than the one that plays.
    static func itemPicture(identifier: String) -> URL? {
        identifier.isEmpty ? nil : URL(string: "https://archive.org/services/img/\(escape(identifier))")
    }

    /// The file name inside a stored `/download/` address. Older versions of the app stored names unescaped,
    /// so a `#` or `?` here belongs to the name.
    static func fileName(inDownloadURL url: URL, identifier: String) -> String? {
        let text = url.absoluteString
        guard let range = text.range(of: "/download/\(escape(identifier))/")
                ?? text.range(of: "/download/\(identifier)/") else { return nil }
        let name = String(text[range.upperBound...])
        return name.isEmpty ? nil : name.removingPercentEncoding ?? name
    }

    /// True for archive.org and its subdomains over HTTPS, the only places the login cookie may be sent.
    static func isArchiveHost(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == "archive.org" || host.hasSuffix(".archive.org")
    }

    // MARK: - Assets

    /// Request headers for a video address: the login cookie, when one is configured and the host is archive.org.
    static func headers(for url: URL, cookie: String?) -> [String: String] {
        guard let cookie, !cookie.isEmpty, isArchiveHost(url) else { return [:] }
        return ["Cookie": cookie]
    }

    /// Where to ask for an address: there. In a test of the swiping it is a server on this Mac, see `FixedFeed`.
    static func loadable(_ url: URL) -> URL {
        #if DEBUG
        return FixedFeed.active?.local(url) ?? url
        #else
        return url
        #endif
    }

    static func asset(url: URL) -> AVURLAsset {
        let url = loadable(url)
        let environment = EnvironmentService.shared
        let headers = headers(for: url, cookie: environment.hasArchiveCookie ? environment.archiveCookie : nil)
        return AVURLAsset(url: url, options: headers.isEmpty ? [:] : ["AVURLAssetHTTPHeaderFieldsKey": headers])
    }

    /// For a video that is played from the byte store: its assets come from a `FilmSession`. This one cannot load anything, so a
    /// place that forgets to ask the session fails at once, and does not play the film in a way that stays black.
    /// Each video gets its own, because data that is shared is told by the identity of the asset.
    static var placeholderAsset: AVURLAsset { AVURLAsset(url: URL(fileURLWithPath: "/no-such-film.mp4")) }

    // MARK: - Escaping

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func escape(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }

    private static func escapePath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).map { escape(String($0)) }.joined(separator: "/")
    }
}
