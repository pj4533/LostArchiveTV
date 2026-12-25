//
//  StoredFile.swift
//  LostArchiveTV
//

import Foundation

/// One film of the byte store, for whoever reads its pictures and sound.
struct StoredFile: ByteRangeReader {
    let store: RangeStore
    let file: StoreFile
    let priority: @Sendable () -> StorePriority

    func bytes(_ range: Range<Int64>) async throws -> Data { try await store.bytes(range, of: file, priority: priority()) }
}

/// The same film for whoever reads its index. Loads pages of 16 kB, so that the rows for the next fragments are there already, and
/// keeps them as long as the film is in use.
actor StoredIndex: ByteRangeReader {
    static let pageBytes: Int64 = 16 * 1024
    /// 4 MB. The rows for two hours of a film with small pictures.
    private static let mostPages = 256

    private let file: StoredFile
    private let size: Int64
    /// Known after the film was opened. What lies outside is picture or sound, and the player needs the same bytes a moment later.
    private var index: Range<Int64>?
    private var pages: [Int64: Task<Data, Error>] = [:]
    private var uses: [Int64: Int] = [:]
    private var count = 0
    private var loads: [Int64: Task<Data, Error>] = [:]
    private var isOver = false

    init(_ file: StoredFile, size: Int64) {
        self.file = file
        self.size = size
    }

    func indexIs(at place: Range<Int64>) { index = place }

    /// Ends all loading. Nothing can be read after that.
    func stop() {
        isOver = true
        loads.values.forEach { $0.cancel() }
    }

    func bytes(_ range: Range<Int64>) async throws -> Data {
        guard range.lowerBound >= 0, range.upperBound <= size else { throw RangeStoreError.outside(size: size) }
        guard !range.isEmpty else { return Data() }
        guard !isOver else { throw CancellationError() }
        if range.count > RangeStore.longestExact || index.map({ !$0.overlaps(range) }) ?? false { return try await file.bytes(range) }

        let wanted = range.lowerBound / Self.pageBytes...(range.upperBound - 1) / Self.pageBytes
        var missing: [ClosedRange<Int64>] = []
        for page in wanted where pages[page] == nil {
            if let last = missing.last, last.upperBound == page - 1 { missing[missing.count - 1] = last.lowerBound...page } else { missing.append(page...page) }
        }
        for run in missing { load(run) }
        let tasks = wanted.map { ($0, pages[$0]) }
        count += 1
        for page in wanted { uses[page] = count }
        forgetOldPages()

        var data = Data(capacity: range.count)
        for (page, task) in tasks {
            guard let task else { continue }
            do {
                let start = page * Self.pageBytes, part = try await task.value, wanted = range.clamped(to: start..<start + Int64(part.count))
                data.append(part.subdata(in: Int(wanted.lowerBound - start)..<Int(wanted.upperBound - start)))
            } catch {
                // The next reader asks again
                if pages[page] == task { pages[page] = nil }
                throw error
            }
        }
        return data
    }

    /// One request for pages in a row. It goes on when the reader gives up, until `stop()`: it is short, and the next one needs it.
    private func load(_ run: ClosedRange<Int64>) {
        let start = run.lowerBound * Self.pageBytes, end = min(size, (run.upperBound + 1) * Self.pageBytes), file = file
        let whole = Task { try await file.store.exactBytes(start..<end, of: file.file, priority: file.priority()) }
        loads[start] = whole
        Task {
            _ = await whole.result
            loads[start] = nil
        }
        for page in run {
            pages[page] = Task {
                let data = try await whole.value, first = Int(page * Self.pageBytes - start)
                return data.subdata(in: first..<min(data.count, first + Int(Self.pageBytes)))
            }
        }
    }

    private func forgetOldPages() {
        guard pages.count > Self.mostPages else { return }
        for page in pages.keys.sorted(by: { uses[$0] ?? 0 < uses[$1] ?? 0 }).prefix(pages.count - Self.mostPages * 3 / 4) {
            pages[page] = nil
            uses[page] = nil
        }
    }
}
