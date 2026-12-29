//
//  SyncPage.swift
//  LostArchiveTV
//
//  What is stored in iCloud. Each device writes 8 pages under its own id and never changes those of another device.
//  Stored values have to stay readable for ever: do not change the format without `minimum`. See docs/icloud_sync.md.
//

import Foundation

struct SyncPage: Codable, Equatable {
    static let currentFormat = 1

    /// The format that wrote it
    var format = SyncPage.currentFormat
    /// The lowest format that may read it
    var minimum = 1
    /// The libraries that this device has joined, sorted
    var libraries: [String]
    /// "iPhone" or "iPad". Only for texts.
    var kind: String
    /// Only for texts. It never decides anything.
    var written: Date
    var state: SyncState

    /// Whether it says the same as another one. When and on what it was written is no reason to write again.
    func says(theSameAs other: SyncPage) -> Bool {
        format == other.format && minimum == other.minimum && libraries == other.libraries && state == other.state
    }
}

enum SyncPageFailure: Error, Equatable {
    case needsNewerApp
    case unreadable
}

enum SyncPageCoder {
    /// The first byte says how the rest is packed. 1 is JSON, compressed with zlib's deflate.
    private static let packing: UInt8 = 1

    private struct Version: Decodable {
        let minimum: Int
    }

    static func data(_ page: SyncPage) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let packed = try (try encoder.encode(page) as NSData).compressed(using: .zlib)
        return Data([packing]) + (packed as Data)
    }

    static func page(_ data: Data) -> Result<SyncPage, SyncPageFailure> {
        guard let first = data.first else { return .failure(.unreadable) }
        guard first == packing else { return .failure(.needsNewerApp) }

        guard let json = try? (Data(data.dropFirst()) as NSData).decompressed(using: .zlib) as Data,
              let version = try? JSONDecoder().decode(Version.self, from: json) else { return .failure(.unreadable) }
        // Looked at before the rest, which a newer app may have changed
        guard version.minimum <= SyncPage.currentFormat else { return .failure(.needsNewerApp) }

        guard let page = try? JSONDecoder().decode(SyncPage.self, from: json), page.state.isValid else {
            return .failure(.unreadable)
        }
        return .success(page)
    }
}

/// Remembers the page in each value. Most values are the same as the last time, and reading one takes a while.
final class SyncPageCache {
    private var pages: [String: (data: Data, page: Result<SyncPage, SyncPageFailure>)] = [:]

    func page(_ data: Data, forKey key: String) -> Result<SyncPage, SyncPageFailure> {
        if let known = pages[key], known.data == data { return known.page }
        let page = SyncPageCoder.page(data)
        pages[key] = (data, page)
        return page
    }
}

/// The keys in iCloud. They never change after a release.
enum SyncKey {
    #if DEBUG
    /// Debug builds share the store with released ones, so they stay out of their keys
    static let prefix = "s1d."
    #else
    static let prefix = "s1."
    #endif

    static func page(_ number: Int, of device: DeviceID, prefix: String) -> String { "\(prefix)\(device).\(number)" }
    static func reset(prefix: String) -> String { prefix + "reset" }

    private static let characters = Array("abcdefghijklmnopqrstuvwxyz0123456789")

    static func newDevice() -> DeviceID {
        String((0..<8).compactMap { _ in characters.randomElement() })
    }

    static func parse(_ key: String, prefix: String) -> (device: DeviceID, page: Int)? {
        guard key.hasPrefix(prefix) else { return nil }
        let parts = key.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 8, parts[0].allSatisfy(characters.contains),
              parts[1].count == 1, let page = Int(parts[1]), (0..<SyncState.pageCount).contains(page) else { return nil }
        return (String(parts[0]), page)
    }
}

/// The readable pages of one device id.
struct DeviceSet {
    var device: DeviceID
    var pages: [Int: SyncPage]

    /// A set with a page missing says less than its device knows, and nothing about what is missing
    var isComplete: Bool { pages.count == SyncState.pageCount }
    var libraries: Set<String> { Set(pages.values.flatMap(\.libraries)) }
    func keys(prefix: String) -> [String] { pages.keys.sorted().map { SyncKey.page($0, of: device, prefix: prefix) } }
    var written: Date? { pages.values.map(\.written).max() }
    var kind: String { pages.values.max { $0.written < $1.written }?.kind ?? "" }
    var state: SyncState {
        pages.values.reduce(into: SyncState()) { $0.join($1.state) }
    }
}

/// What the store holds at one moment. It can be old, or only a part.
struct CloudReading {
    private(set) var sets: [DeviceID: DeviceSet] = [:]
    /// Pages that are damaged. They are skipped and never count as empty.
    private(set) var unreadable = 0
    private(set) var needsNewerApp = false
    private(set) var reset: String?
    private var sizes: [String: Int]
    private let prefix: String

    /// iCloud takes 1 MB. This leaves room for the pages of other devices that have not arrived yet.
    static let byteLimit = 700_000
    static let keyLimit = 1024

    init(values: [String: Data], prefix: String, cache: SyncPageCache = SyncPageCache()) {
        sizes = values.reduce(into: [:]) { $0[$1.key] = $1.key.utf8.count + $1.value.count }
        self.prefix = prefix
        reset = values[SyncKey.reset(prefix: prefix)].flatMap { String(data: $0, encoding: .utf8) }

        for (key, value) in values {
            guard let place = SyncKey.parse(key, prefix: prefix) else { continue }
            switch cache.page(value, forKey: key) {
            case .success(let page):
                sets[place.device, default: DeviceSet(device: place.device, pages: [:])].pages[place.page] = page
            case .failure(.needsNewerApp):
                needsNewerApp = true
            case .failure(.unreadable):
                unreadable += 1
            }
        }
    }

    /// Everything in the store, whether it is ours or not
    var bytes: Int { sizes.values.reduce(0, +) }

    /// - Parameter outdated: Sets that are deleted as soon as the values are there
    func hasRoom(for values: [String: Data], without outdated: [DeviceSet] = []) -> Bool {
        let leaving = Set(outdated.flatMap { $0.keys(prefix: prefix) })
        let after = sizes.filter { !leaving.contains($0.key) }.merging(values.map { ($0.key, $0.key.utf8.count + $0.value.count) }, uniquingKeysWith: { $1 })
        return after.values.reduce(0, +) <= Self.byteLimit && after.count <= Self.keyLimit
    }

    /// The sets that share a library with `libraries`, directly or through other sets
    func mine(_ libraries: Set<String>) -> [DeviceSet] {
        var known = libraries
        var found: [DeviceID: DeviceSet] = [:]
        var isGrowing = true
        while isGrowing {
            isGrowing = false
            for (device, set) in sets where found[device] == nil && !set.libraries.isDisjoint(with: known) {
                found[device] = set
                known.formUnion(set.libraries)
                isGrowing = true
            }
        }
        return found.values.sorted { $0.device < $1.device }
    }

    /// All other sets. They are never joined without an answer.
    func foreign(_ libraries: Set<String>) -> [DeviceSet] {
        let mine = Set(mine(libraries).map(\.device))
        return sets.values.filter { !mine.contains($0.device) }.sorted { $0.device < $1.device }
    }
}

extension Sequence where Element == DeviceSet {
    var state: SyncState { reduce(into: SyncState()) { $0.join($1.state) } }
    var libraries: Set<String> { reduce(into: Set()) { $0.formUnion($1.libraries) } }
}
