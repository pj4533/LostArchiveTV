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

    /// What each address answers now.
    func answers(of sources: [PlaybackSource], item: String) async -> [URL: StatusAnswer?] {
        await withTaskGroup(of: (URL, StatusAnswer?).self) { group in
            for url in Set(sources.map(\.playURL)) {
                group.addTask { (url, await ask(url, item: item)) }
            }
            var found: [URL: StatusAnswer?] = [:]
            for await (url, answer) in group { found.updateValue(answer, forKey: url) }
            return found
        }
    }

    private func ask(_ url: URL, item: String) async -> StatusAnswer? {
        let answer = await store.answer(of: ArchiveAddress.loadable(url), item: item)
        if let answer, answer.isServed {
            for host in Set([url.host, answer.host].compactMap { $0 }) { record.noteFile(of: item, host: host) }
        }
        return answer
    }

    /// Asks servers that refuse one item for the first byte of another, so that `record` knows whether they refuse this client. For
    /// a server of which no other item is known, the permanent address of any other item has to do.
    func askForAnother(than item: String, hosts: Set<String>) async {
        for host in hosts {
            let known = record.addresses(on: host, besides: item)
            // Another one may be gone or private too
            for (other, url) in (known.isEmpty ? record.permanentAddresses(besides: item) : known).prefix(3) {
                guard !Task.isCancelled else { return }
                guard await ask(url, item: other)?.isServed == true else { continue }
                if known.isEmpty { record.notePermanent(of: other) }
                break
            }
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
