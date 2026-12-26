//
//  PackagerSource.swift
//  LostArchiveTV
//

#if canImport(Packager)
import Foundation
import os
import Packager

/// Gives the C library the bytes of a film out of `RangeStore`.
///
/// The library asks and waits, on the queue of its session. That queue blocks while the bytes come; the store and its tasks
/// run elsewhere. Every wait can be ended from outside with `cancel(_:)`.
final class PackagerSource: @unchecked Sendable {
    /// One call into the library.
    final class Job: Sendable {
        fileprivate let isCancelled = OSAllocatedUnfairLock(initialState: false)
    }

    private struct State {
        var job: Job?
        /// What the queue is waiting for.
        var waiting: Task<Void, Never>?
        var priority: StorePriority
        /// Loading ahead that has not ended yet, also what was replaced by something further on.
        var ahead: [UUID: Task<Void, Never>] = [:]
        var isOver = false
    }

    /// Bytes are asked for in parts of this size. The store loads whole blocks, but gives a part as soon as it is here.
    private static let part: Int64 = 64 * 1024
    private static let keptParts = 48
    /// How far to load ahead once a film is read in order.
    private static let ahead: Int64 = 1 << 20

    let size: Int64
    private let film: @Sendable (Range<Int64>, StorePriority) async throws -> Data
    private let state: OSAllocatedUnfairLock<State>

    // The rest is only touched on the queue of the session.
    private var parts: [Int64: Data] = [:]
    private var recent: [Int64] = []
    /// Places where the film is being read in order. Sound and picture can be two of them.
    private var streams: [(next: Int64, loadsTo: Int64, id: UUID)] = []
    /// Why the last job got no bytes.
    private(set) var failure: Error?

    init(_ file: StoreFile, size: Int64, store: RangeStore, priority: StorePriority) {
        self.size = size
        film = { try await store.bytes($0, of: file, priority: $1) }
        state = OSAllocatedUnfairLock(initialState: State(priority: priority))
    }

    /// A film that was damaged. Whoever made it tells the store for whom it reads.
    init(_ restored: RestoredFile, priority: StorePriority) {
        size = restored.size
        film = { range, _ in try await restored.bytes(range) }
        state = OSAllocatedUnfairLock(initialState: State(priority: priority))
    }

    deinit { stopLoadingAhead() }

    /// Who the next bytes are for.
    func setPriority(_ priority: StorePriority) { state.withLock { $0.priority = priority } }

    // MARK: - Jobs

    /// - Throws: `CancellationError` when the job was cancelled before its turn.
    func begin(_ job: Job) throws {
        failure = nil
        state.withLock { $0.job = job }
        guard job.isCancelled.withLock({ $0 }) else { return }
        end()
        throw CancellationError()
    }

    func end() { state.withLock { $0.job = nil } }

    /// From any thread. The call into the library returns soon after.
    func cancel(_ job: Job) {
        job.isCancelled.withLock { $0 = true }
        let task = state.withLock { $0.job === job ? $0.waiting : nil }
        task?.cancel()
    }

    /// Nobody will read here any more. From any thread.
    func stopLoadingAhead() {
        let tasks = state.withLock { state in
            state.isOver = true
            defer { state.ahead = [:] }
            return Array(state.ahead.values)
        }
        tasks.forEach { $0.cancel() }
    }

    // MARK: - What the library calls

    var isCancelled: Bool { state.withLock { $0.job }?.isCancelled.withLock { $0 } ?? true }

    func read(_ offset: Int64, into buffer: UnsafeMutablePointer<UInt8>, _ count: Int) -> Int32 {
        guard offset >= 0, offset < size, count > 0 else { return 0 }
        let index = offset / Self.part
        guard let data = parts[index] ?? load(index) else { return PACKAGER_CANCELLED.rawValue }
        let start = Int(offset - index * Self.part), most = min(count, data.count - start)
        guard most > 0 else { return 0 }
        data.copyBytes(to: buffer, from: (data.startIndex + start)..<(data.startIndex + start + most))
        return Int32(most)
    }

    // MARK: - Loading

    private func range(_ index: Int64) -> Range<Int64> { index * Self.part..<min(size, (index + 1) * Self.part) }

    private func load(_ index: Int64) -> Data? {
        loadAhead(of: range(index))
        do {
            let data = try wait(for: range(index))
            parts[index] = data
            recent.append(index)
            if recent.count > Self.keptParts { parts[recent.removeFirst()] = nil }
            return data
        } catch RangeStoreError.outside {
            return Data()       // the film is shorter than it said
        } catch {
            failure = error
            return nil
        }
    }

    private func wait(for range: Range<Int64>) throws -> Data {
        let result = OSAllocatedUnfairLock<Result<Data, Error>>(initialState: .failure(CancellationError()))
        let isHere = DispatchSemaphore(value: 0)
        let priority = state.withLock { $0.priority }
        let task = Task.detached(priority: .userInitiated) { [film] in
            let bytes: Result<Data, Error>
            do { bytes = .success(try await film(range, priority)) } catch { bytes = .failure(error) }
            result.withLock { $0 = bytes }
            isHere.signal()
        }
        state.withLock { $0.waiting = task }
        if isCancelled { task.cancel() }        // cancelled just before the task was known
        isHere.wait()
        state.withLock { $0.waiting = nil }
        return try result.withLock { $0 }.get()
    }

    /// The store loads only what somebody waits for. So somebody waits for what comes next.
    private func loadAhead(of range: Range<Int64>) {
        let known = streams.firstIndex { $0.next == range.lowerBound }
        var loadsTo = range.upperBound
        if let known {
            loadsTo = streams[known].loadsTo
            if loadsTo - range.upperBound >= Self.ahead / 2 {
                streams[known].next = range.upperBound
                return
            }
            streams.remove(at: known)       // its task may go on; a new one waits for what is behind it, too
            loadsTo = min(size, range.upperBound + Self.ahead)
        } else {
            // A jump. The block that is being loaded for it is worth having whole
            loadsTo = min(size, (range.lowerBound / RangeStore.blockBytes + 1) * RangeStore.blockBytes)
        }
        while streams.count > 2 { stopAhead(streams.removeFirst().id) }
        let rest = range.upperBound..<max(range.upperBound, loadsTo)
        let id = UUID()
        streams.append((range.upperBound, loadsTo, id))
        guard !rest.isEmpty else { return }
        state.withLock { [film, state] now in
            guard !now.isOver else { return }
            now.ahead[id] = Task.detached { [priority = now.priority] in
                _ = try? await film(rest, priority)
                state.withLock { $0.ahead[id] = nil }
            }
        }
    }

    private func stopAhead(_ id: UUID) { state.withLock { $0.ahead.removeValue(forKey: id) }?.cancel() }
}
#endif
