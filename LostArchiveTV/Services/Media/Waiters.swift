//
//  Waiters.swift
//  LostArchiveTV
//

import Foundation

/// Tasks that wait for something to happen on the main actor, in the order in which they came.
@MainActor
final class Waiters {
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []

    /// Returns after a call of `wakeFirst()` or `wakeAll()`, and at once when the task is cancelled.
    func wait() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() } else { waiting.append((id, continuation)) }
            }
        } onCancel: {
            Task { @MainActor in self.wake(id) }
        }
    }

    func wakeFirst() {
        guard !waiting.isEmpty else { return }
        waiting.removeFirst().continuation.resume()
    }

    func wakeAll() {
        let all = waiting
        waiting = []
        all.forEach { $0.continuation.resume() }
    }

    private func wake(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume()
    }
}

/// Lets one task at a time do its work. The others wait, and can give up while they do.
@MainActor
final class OneAtATime {
    private var isBusy = false
    private let waiters = Waiters()

    func run<Value: Sendable>(_ work: @MainActor () async throws -> Value) async throws -> Value {
        while isBusy {
            await waiters.wait()
            guard Task.isCancelled else { continue }
            // It may have been this one's turn
            if !isBusy { waiters.wakeFirst() }
            throw CancellationError()
        }
        try Task.checkCancellation()
        isBusy = true
        defer {
            isBusy = false
            waiters.wakeFirst()
        }
        return try await work()
    }
}
