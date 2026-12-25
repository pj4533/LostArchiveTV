//
//  ServedMedia.swift
//  LostArchiveTV
//

import Foundation

/// A film that AVPlayer plays from this app: a playlist and its pieces, which are made when they are asked for.
protocol ServedMedia: Sendable {
    /// - Parameter name: the last part of the address, for example `film.m3u8` or `12.m4s`.
    /// - Returns: nil for a name that does not exist. A known piece that is not ready yet is an answer whose bytes come later:
    ///   see `MediaServer` for why this must not wait.
    func answer(for name: String) async -> MediaAnswer?
}

struct MediaAnswer: Sendable {
    /// Gives the next bytes, or nil at the end. The next call comes when the player has taken the last ones.
    typealias Next = @Sendable () async throws -> Data?

    let type: String
    /// The exact number of bytes. Nil when it is unknown until the last one is made.
    let length: Int?
    let next: Next

    static let playlistType = "application/vnd.apple.mpegurl"
    static let fragmentType = "video/mp4"
    static let transportType = "video/mp2t"

    /// - Parameter next: throws when the rest will never come. The player then sees a broken connection.
    init(type: String, length: Int?, next: @escaping Next) {
        self.type = type
        self.length = length
        self.next = next
    }

    init(_ data: Data, type: String) {
        let rest = Once(data)
        self.init(type: type, length: data.count) { await rest.take() }
    }

    static func playlist(_ text: String) -> MediaAnswer { MediaAnswer(Data(text.utf8), type: playlistType) }

    /// Bytes whose number is known before they are here.
    static func later(type: String, length: Int, _ make: @escaping @Sendable () async throws -> Data) -> MediaAnswer {
        let rest = Once(true)
        return MediaAnswer(type: type, length: length) { await rest.take() == nil ? nil : try await make() }
    }

    private actor Once<Value: Sendable> {
        private var value: Value?
        init(_ value: Value) { self.value = value }
        func take() -> Value? {
            defer { value = nil }
            return value
        }
    }
}

/// The first lines of an HTTP request. The server needs no more of it than this.
struct MediaRequest: Equatable, Sendable {
    let method: String
    let path: String
    /// First and last byte as asked for. No last one means "to the end", no first one "the last so many".
    let range: (first: Int?, last: Int?)?
    let closes: Bool

    /// Longer ones are not from AVPlayer.
    static let longest = 32_768

    /// Takes the first complete request out of `data`. Nil while it is not complete.
    static func take(from data: inout Data) -> MediaRequest? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        data = Data(data[end.upperBound...])
        return MediaRequest(lines)
    }

    private init(_ lines: [String]) {
        let start = (lines.first ?? "").split(separator: " ")
        method = start.first.map(String.init) ?? ""
        path = start.count > 1 ? String(start[1].prefix { $0 != "?" }) : ""
        var range: (Int?, Int?)?, closes = start.last == "HTTP/1.0"
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0].lowercased() {
            case "range": range = Self.range(parts[1])
            case "connection": closes = parts[1].lowercased() == "close"
            default: break
            }
        }
        self.range = range
        self.closes = closes
    }

    private static func range(_ text: String) -> (Int?, Int?)? {
        guard text.hasPrefix("bytes=") else { return nil }
        let parts = text.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let first = Int(parts[0]), last = Int(parts[1])
        guard first != nil || last != nil else { return nil }
        return (first, last)
    }

    /// The bytes asked for of a whole that has `length`. Nil when there are none.
    func part(of length: Int) -> Range<Int>? {
        guard let range else { return 0..<length }
        guard let first = range.first else {
            guard let last = range.last, last > 0, length > 0 else { return nil }
            return max(0, length - last)..<length
        }
        let end = min(length, range.last.map { $0 < .max ? $0 + 1 : $0 } ?? length)
        return first >= 0 && first < end ? first..<end : nil
    }

    static func == (one: MediaRequest, other: MediaRequest) -> Bool {
        one.method == other.method && one.path == other.path && one.closes == other.closes
            && one.range?.first == other.range?.first && one.range?.last == other.range?.last
    }
}
