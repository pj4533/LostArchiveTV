//
//  ItemInspector.swift
//  LostArchiveTV
//

import Foundation

/// Asks the servers about a video that the player could not get. The player's own errors name no address and no status, and
/// can mean many things. Its requests are single bytes, and go through the same throttle as everything else.
struct ItemInspector: Sendable {
    static let shared: ItemInspector = {
        let archive = ArchiveService()
        // Nothing is kept: what this reads is not for playing
        var configuration = RangeStore.Configuration()
        configuration.memoryBytes = 1_000_000
        return ItemInspector(store: RangeStore(configuration: configuration, disk: nil), record: .shared,
                             askAboutAnother: { await archive.askAboutAnother(than: $0) })
    }()

    let store: RangeStore
    let record: ControlRecord
    /// Asks the metadata service about any other item, so that `record` knows whether the service works.
    let askAboutAnother: @Sendable (_ item: String) async -> Void

    /// More refused items than one client normally sees in a minute.
    var isBlocked: Bool { get async { await store.throttle.isBlocked } }

    /// The status with which each address answers now.
    func statuses(of sources: [PlaybackSource], item: String) async -> [URL: Int?] {
        await withTaskGroup(of: (URL, Int?).self) { group in
            for url in Set(sources.map(\.playURL)) {
                group.addTask { (url, await store.status(of: ArchiveAddress.loadable(url), item: item)) }
            }
            var found: [URL: Int?] = [:]
            for await (url, status) in group {
                found.updateValue(status, forKey: url)
                if let status, (200..<300).contains(status), let host = url.host { record.noteFile(of: item, host: host) }
            }
            return found
        }
    }

    /// Whether a server gives out the file, with the size that the metadata states. A page about some trouble in its place
    /// makes the player say that the file is of no known kind.
    func isServed(_ file: ArchiveFile, from sources: [PlaybackSource], item: String, within seconds: Double = 15) async -> Bool {
        let stored = StoreFile(identifier: item, name: file.name, mirrors: sources.map { ArchiveAddress.loadable($0.playURL) }, size: file.byteCount)
        let isServed = await withTaskGroup(of: Bool.self) { group in
            // The store itself would ask for ever
            group.addTask { (try? await store.bytes(0..<16, of: stored))?.isEmpty == false }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        await store.close(stored)
        return isServed
    }
}
